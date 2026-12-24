import SIOPKit
import SwiftUI

/// The RP as an App Clip. What it is here to find out is whether a response
/// sent by the SIOP app reaches it at all, and in what shape: an App Clip
/// cannot register a URL scheme or Universal Links, so the only ways back are
/// an App Clip invocation — a Local Experience before release, the default
/// App Clip link after.
@main
struct RPClipApp: App {
    @StateObject private var model = ClipModel()

    var body: some Scene {
        WindowGroup {
            ClipView(model: model)
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    model.receive(activity.webpageURL, via: "NSUserActivity.webpageURL")
                }
                .onOpenURL { url in
                    model.receive(url, via: "onOpenURL")
                }
        }
    }
}

/// One line of what happened, in order, so a screenshot is a record.
struct LogEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let title: String
    let detail: String
}

/// The request the clip sent, kept until its answer arrives. The clip can be
/// terminated while the SIOP app is in front, so it lives in user defaults.
struct PendingRequest: Codable {
    let nonce: String
    let state: String
    let algorithm: SigningAlgorithm
}

@MainActor
final class ClipModel: ObservableObject {
    @Published private(set) var log: [LogEntry] = []
    @Published var algorithm: SigningAlgorithm = .es256

    let redirectURI = Bundle.main.object(forInfoDictionaryKey: "CLIPRedirectURI") as? String
        ?? "https://rp.example.com/clip/callback"

    private static let pendingKey = "pending"

    func start() {
        let pending = PendingRequest(nonce: Self.random(), state: Self.random(), algorithm: algorithm)
        guard let data = try? JSONEncoder().encode(pending) else { return }
        UserDefaults.standard.set(data, forKey: Self.pendingKey)

        var components = URLComponents()
        components.scheme = "openid"
        components.host = ""
        var items = [
            URLQueryItem(name: "response_type", value: "id_token"),
            URLQueryItem(name: "scope", value: "openid"),
            URLQueryItem(name: "client_id", value: redirectURI),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "nonce", value: pending.nonce),
            URLQueryItem(name: "state", value: pending.state),
        ]
        if algorithm == .es256 {
            items.append(URLQueryItem(name: "registration", value: #"{"id_token_signed_response_alg":"ES256"}"#))
        }
        components.queryItems = items
        guard let url = components.url else { return }

        add("Sent", url.absoluteString)
        UIApplication.shared.open(url) { [weak self] opened in
            Task { @MainActor in
                self?.add("openid: opened", opened ? "yes" : "no — nothing on the device took it")
            }
        }
    }

    /// Records the URL exactly as it arrived, then reads the response from the
    /// fragment, as Core Section 7 sends it, or from the query, in case the
    /// invocation lost the fragment.
    func receive(_ url: URL?, via channel: String) {
        guard let url else {
            add("Launched via \(channel)", "no URL")
            return
        }
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        add("Launched via \(channel)", """
            \(url.absoluteString)
            fragment: \(fragment.map { "\($0.count) characters" } ?? "none")
            query items: \(query.map(\.name).joined(separator: ", "))
            """)

        var parameters: [String: String] = [:]
        if let fragment {
            for item in URLComponents(string: "?" + fragment)?.queryItems ?? [] {
                parameters[item.name] = item.value
            }
        }
        for item in query where parameters[item.name] == nil {
            parameters[item.name] = item.value
        }
        guard let idToken = parameters["id_token"] else {
            if let error = parameters["error"] { add("Error response", error) }
            return
        }
        verify(idToken: idToken, state: parameters["state"], from: fragment != nil ? "fragment" : "query")
    }

    private func verify(idToken: String, state: String?, from part: String) {
        guard let data = UserDefaults.standard.data(forKey: Self.pendingKey),
              let pending = try? JSONDecoder().decode(PendingRequest.self, from: data)
        else {
            add("Not verified", "id_token arrived in the \(part), but this clip has no pending request")
            return
        }
        guard state == pending.state else {
            add("Rejected", "state does not match the request this clip sent")
            return
        }
        do {
            let claims = try SelfIssuedIDTokenValidator.validate(
                idToken: idToken,
                expectedAudience: redirectURI,
                expectedNonce: pending.nonce,
                expectedAlgorithm: pending.algorithm
            )
            UserDefaults.standard.removeObject(forKey: Self.pendingKey)
            add("Verified (\(pending.algorithm.rawValue), from the \(part))", "sub: \(claims["sub"] as? String ?? "?")")
        } catch {
            add("Rejected", String(describing: error))
        }
    }

    private func add(_ title: String, _ detail: String) {
        log.insert(LogEntry(title: title, detail: detail), at: 0)
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct ClipView: View {
    @ObservedObject var model: ClipModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("alg", selection: $model.algorithm) {
                        ForEach(SigningAlgorithm.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Button("Sign in with SIOP") { model.start() }
                    LabeledContent("redirect_uri", value: model.redirectURI)
                        .font(.footnote)
                }
                Section("Log") {
                    ForEach(model.log) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.headline)
                            Text(entry.detail).font(.caption.monospaced()).textSelection(.enabled)
                            Text(entry.time, style: .time).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("SIOP RP Clip")
        }
    }
}
