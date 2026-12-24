import SwiftUI

/// The full app an App Clip has to have. Installing it replaces the clip, so
/// it says so rather than pretending to be the RP.
@main
struct RPHostApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("SIOP RP").font(.title)
                Text("The RP lives in the App Clip. This app exists because an App Clip needs one.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
