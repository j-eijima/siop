import SIOPKit
import SwiftUI

/// SIOPApp with one addition: every ID Token carries an App Attest result
/// naming this app (docs/decisions/0018). Everything else is SIOPApp's own
/// code, compiled in unchanged.
@main
struct SIOPAppliedIdPApp: App {
    @StateObject private var session = AuthenticationSession(additionalClaims: AppAttestClaims())

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                // Section 7.1: requests arrive at the `openid:` authorization endpoint.
                .onOpenURL { session.receive($0) }
#if DEBUG
                .task { session.receiveLaunchRequestIfProvided() }
#endif
        }
    }
}
