package jp.co.pendako.siop.applied

import android.app.Application
import jp.co.pendako.siop.app.ResponseClaims
import jp.co.pendako.siop.app.SiopParts

/**
 * The pure app, with a fresh key attested for each response and the attestation signed
 * into every response. Everything else — screens, records, the protocol — is
 * the pure app's.
 */
class AppliedApplication : Application(), SiopParts {
    override fun responseClaims(): ResponseClaims = KeyAttestation.responseClaims()
}
