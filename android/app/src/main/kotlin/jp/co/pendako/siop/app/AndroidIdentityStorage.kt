package jp.co.pendako.siop.app

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.ProviderException
import java.security.spec.ECGenParameterSpec
import jp.co.pendako.siop.KeyPairProvider
import jp.co.pendako.siop.SigningAlgorithm
import jp.co.pendako.siop.SiopError
import jp.co.pendako.siop.SiopIdentity
import jp.co.pendako.siop.SiopIdentityKeys
import jp.co.pendako.siop.SiopIdentityRecordFormat
import jp.co.pendako.siop.SiopIdentityRecords
import jp.co.pendako.siop.SiopKeyProvider

/**
 * Private keys in the Android Keystore, by alias. They never leave it:
 * signing happens inside the keystore.
 *
 * An ES256 key is a P-256 key in StrongBox where the device has one, and in
 * the ordinary keystore otherwise. RS256 keys stay in the ordinary keystore:
 * StrongBox makes RSA keys on few devices (docs/decisions/0017).
 *
 * @param configure applied to every key's parameters before it is made, told
 *   the RP the key will answer. Nothing by default; an app built on this one
 *   can use it to have the keystore record something about the key, such as
 *   an attestation challenge.
 */
class AndroidKeystoreIdentityKeys(
    private val configure: KeyGenParameterSpec.Builder.(clientId: String) -> Unit = {},
) : SiopIdentityKeys {

    override fun key(alias: String): SiopKeyProvider? = guarded {
        val entry = keyStore().getEntry(alias, null) ?: return@guarded null
        val signing = entry as? KeyStore.PrivateKeyEntry
            ?: throw SiopError.InvalidKey("$alias is not a signing key")
        // RSA or EC: the public key's type says which algorithm it signs.
        KeyPairProvider(signing.privateKey, signing.certificate.publicKey)
    }

    override fun createKey(alias: String, algorithm: SigningAlgorithm, clientId: String): SiopKeyProvider = guarded {
        when (algorithm) {
            SigningAlgorithm.RS256 -> generate(KeyProperties.KEY_ALGORITHM_RSA, rsaSpec(alias, clientId))
            SigningAlgorithm.ES256 -> generateEc(alias, clientId)
        }
    }

    private fun rsaSpec(alias: String, clientId: String): KeyGenParameterSpec =
        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setKeySize(2048)
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
            .apply { configure(clientId) }
            .build()

    private fun ecSpec(alias: String, clientId: String, strongBox: Boolean): KeyGenParameterSpec =
        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .apply { if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) setIsStrongBoxBacked(true) }
            .apply { configure(clientId) }
            .build()

    /** In StrongBox when the device has one; a device without says so only by refusing. */
    private fun generateEc(alias: String, clientId: String): SiopKeyProvider {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                return generate(KeyProperties.KEY_ALGORITHM_EC, ecSpec(alias, clientId, strongBox = true))
            } catch (unavailable: StrongBoxUnavailableException) {
                // Falls through to the ordinary keystore.
            }
        }
        return generate(KeyProperties.KEY_ALGORITHM_EC, ecSpec(alias, clientId, strongBox = false))
    }

    private fun generate(keyAlgorithm: String, spec: KeyGenParameterSpec): SiopKeyProvider {
        val generator = KeyPairGenerator.getInstance(keyAlgorithm, PROVIDER)
        generator.initialize(spec)
        val pair = generator.generateKeyPair()
        return KeyPairProvider(pair.private, pair.public)
    }

    override fun removeKey(alias: String) = guarded { keyStore().deleteEntry(alias) }

    private fun keyStore(): KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }

    /** The keystore's own failures, as the error the rest of the app knows. */
    private inline fun <T> guarded(block: () -> T): T = try {
        block()
    } catch (cause: GeneralSecurityException) {
        throw SiopError.Storage(cause.toString())
    } catch (cause: ProviderException) {
        throw SiopError.Storage(cause.toString())
    } catch (cause: IOException) {
        throw SiopError.Storage(cause.toString())
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
    }
}

/**
 * Identity records as JSON files, one per identity.
 *
 * Kept where nothing is backed up (`Context.noBackupFilesDir`): the keys they
 * describe cannot leave the Android Keystore, so a record restored without
 * its key would list an identity that can never answer. Records and keys go
 * together when the app is removed.
 */
class FileIdentityRecords(private val directory: File) : SiopIdentityRecords {

    override fun loadAll(): List<SiopIdentity> {
        if (!directory.exists()) return emptyList()
        val files = directory.listFiles { file -> file.name.endsWith(SUFFIX) }
            ?: throw SiopError.Storage("cannot list $directory")
        val texts = files.map { file ->
            try {
                file.readText()
            } catch (cause: IOException) {
                throw SiopError.Storage(cause.toString())
            }
        }
        return SiopIdentityRecordFormat.decode(texts)
    }

    /**
     * Returns only once the record would survive a power loss. A record is
     * saved before a response signed by its identity leaves the app, and from
     * then on the RP knows that subject: a record lost afterwards would leave
     * its key unreachable, and the next answer to that RP a different person.
     *
     * Written beside the record, synced, and renamed over it, then the
     * directory synced for the rename — so a record is never left half
     * written, and a partial file, never read, is all a crash can leave.
     */
    override fun save(identity: SiopIdentity) = guarded {
        ensureDirectory()
        val target = File(directory, identity.id + SUFFIX)
        val partial = File(directory, identity.id + SUFFIX + PARTIAL)
        FileOutputStream(partial).use { out ->
            out.write(SiopIdentityRecordFormat.encode(identity).toByteArray())
            out.fd.sync()
        }
        if (!partial.renameTo(target)) throw SiopError.Storage("cannot write $target")
        sync(directory)
    }

    override fun remove(id: String) = guarded {
        val file = File(directory, id + SUFFIX)
        if (file.exists() && !file.delete()) throw SiopError.Storage("cannot delete $file")
        if (directory.exists()) sync(directory)
    }

    private fun ensureDirectory() {
        if (directory.isDirectory) return
        if (!directory.mkdirs()) throw SiopError.Storage("cannot create $directory")
        directory.parentFile?.let(::sync)
    }

    /** A directory's entries are durable only once the directory itself is synced. */
    private fun sync(directory: File) {
        val descriptor = Os.open(directory.path, OsConstants.O_RDONLY, 0)
        try {
            Os.fsync(descriptor)
        } finally {
            Os.close(descriptor)
        }
    }

    private inline fun <T> guarded(block: () -> T): T = try {
        block()
    } catch (cause: IOException) {
        throw SiopError.Storage(cause.toString())
    } catch (cause: ErrnoException) {
        throw SiopError.Storage(cause.toString())
    }

    private companion object {
        const val SUFFIX = ".json"
        const val PARTIAL = ".partial"
    }
}
