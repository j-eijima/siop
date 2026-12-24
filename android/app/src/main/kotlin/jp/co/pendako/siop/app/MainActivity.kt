package jp.co.pendako.siop.app

import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.core.net.toUri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import java.io.File
import jp.co.pendako.siop.AuthorizationRequest
import jp.co.pendako.siop.SiopIdentity
import jp.co.pendako.siop.SiopIdentityKeys
import jp.co.pendako.siop.SiopIdentityStore
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val model: SessionModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)

        setContent {
            SiopTheme {
                Surface(Modifier.fillMaxSize()) {
                    RootScreen(model = model, onRespond = ::openRedirect)
                }
            }
        }

        // An activity recreated — turned to landscape, or brought back after
        // its process was ended — has handled its request already. Handling
        // it again could offer a request the user has answered; one still
        // waiting is kept by the model, or restored from its saved state.
        if (savedInstanceState == null) handle(intent)
    }

    // launchMode is singleTask, so a request arriving while the app is running
    // comes here rather than through onCreate.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent) {
        val data = intent.data ?: return
        if (data.scheme != "openid") return
        model.session.receive(data.toString())
    }

    /**
     * Hands the response to the RP. The browser that started the request cannot
     * be named, so this goes to whichever app handles the redirect URI.
     *
     * Returns false when nothing can open it. A `client_id` may name any
     * scheme (Section 7.2), including one no installed app handles, so this is
     * an outcome to report rather than a crash to let happen.
     */
    private fun openRedirect(url: String): Boolean = try {
        startActivity(Intent(Intent.ACTION_VIEW, url.toUri()).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        })
        true
    } catch (cause: ActivityNotFoundException) {
        false
    } catch (cause: SecurityException) {
        false
    }
}

/**
 * Holds the session across configuration changes, so turning the device
 * mid-consent keeps the request on screen and mid-approval keeps gathering.
 *
 * Android can also end the process while a request waits for the user — the
 * user switched away to check who is asking, say. The model does not survive
 * that, but its saved state does: the request waiting is kept there until it
 * is answered, and a new model takes it up again, so the RP is not left
 * waiting for an answer that will never come.
 *
 * Its keys and the claims added to each response come from the application
 * when that is a [SiopParts], and are this app's own otherwise.
 */
class SessionModel internal constructor(
    application: Application,
    val session: AuthenticationSession,
) : AndroidViewModel(application) {
    constructor(application: Application, savedState: SavedStateHandle) : this(
        application,
        AuthenticationSession(
            store = SiopIdentityStore(
                records = FileIdentityRecords(File(application.noBackupFilesDir, "identities")),
                keys = (application as? SiopParts ?: object : SiopParts {}).identityKeys(),
                aliasPrefix = KEY_ALIAS_PREFIX,
                adoptsPerRpKeys = true,
            ),
            responseClaims = (application as? SiopParts ?: object : SiopParts {}).responseClaims(),
            onPendingChange = { savedState[PENDING_REQUEST] = it },
        ),
    ) {
        savedState.get<String>(PENDING_REQUEST)?.let(session::receive)
    }

    /** Approval belongs to the retained model, not to a screen composition. */
    fun approve(request: AuthorizationRequest, identity: SiopIdentity?, deliver: (String) -> Boolean) {
        viewModelScope.launch { session.approve(request, identity, deliver) }
    }

    companion object {
        const val PENDING_REQUEST = "pending-request"
    }
}

/**
 * What an app built on this one can replace, by having its `Application`
 * implement this. Each default is what this app does on its own.
 */
interface SiopParts {
    /** Where identities' keys are made and kept. */
    fun identityKeys(): SiopIdentityKeys = AndroidKeystoreIdentityKeys()

    /** Claims signed into each response beyond the ones Section 7.4 requires. */
    fun responseClaims(): ResponseClaims = ResponseClaims.NONE
}

/**
 * Shared with the key-per-RP version, so that the keys it made for each RP
 * are found and taken over as identities (docs/decisions/0011).
 */
private const val KEY_ALIAS_PREFIX = "jp.co.pendako.siop.key"
