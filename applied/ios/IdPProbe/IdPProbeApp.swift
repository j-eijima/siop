import CryptoKit
import DeviceCheck
import StoreKit
import SwiftUI

/// What a SIOP app could show an RP about itself, tried one by one on a real
/// device. Here it is the IdP that is attested — the opposite of the usual
/// arrangement, where a client app proves itself to its own server — so each
/// result is read as "could an RP check this about the app that answered it?"
@main
struct IdPProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

struct ProbeResult: Identifiable {
    let id = UUID()
    let name: String
    let outcome: String
}

@MainActor
final class Prober: ObservableObject {
    @Published private(set) var results: [ProbeResult] = []
    @Published private(set) var running = false

    func runAll() async {
        running = true
        results = []
        await probe("Secure Enclave", secureEnclave)
        await probe("App Attest", appAttest)
        await probe("DeviceCheck", deviceCheck)
        await probe("AppTransaction", appTransaction)
        running = false
    }

    private func probe(_ name: String, _ body: () async throws -> String) async {
        let outcome: String
        do {
            outcome = try await body()
        } catch {
            outcome = "error: \(error)"
        }
        results.append(ProbeResult(name: name, outcome: outcome))
    }

    /// The key an ES256 identity would hold (docs/decisions/0017).
    private func secureEnclave() throws -> String {
        guard SecureEnclave.isAvailable else { return "not available" }
        let key = try SecureEnclave.P256.Signing.PrivateKey()
        let signature = try key.signature(for: Data("probe".utf8))
        let valid = key.publicKey.isValidSignature(signature, for: Data("probe".utf8))
        return "P-256 key made and signed; signature \(valid ? "verifies" : "does NOT verify")"
    }

    /// The attestation an RP would check to know which app answered. The
    /// clientDataHash would bind it to the request's nonce and the subject;
    /// here it is a fixed value, since only availability is being probed.
    private func appAttest() async throws -> String {
        let service = DCAppAttestService.shared
        guard service.isSupported else { return "not supported" }
        let keyID = try await service.generateKey()
        let clientDataHash = Data(SHA256.hash(data: Data("nonce‖sub".utf8)))
        let attestation = try await service.attestKey(keyID, clientDataHash: clientDataHash)
        let assertion = try await service.generateAssertion(keyID, clientDataHash: clientDataHash)
        return "keyId \(keyID.prefix(12))…; attestation \(attestation.count) bytes; assertion \(assertion.count) bytes"
    }

    private func deviceCheck() async throws -> String {
        let device = DCDevice.current
        guard device.isSupported else { return "not supported" }
        let token = try await device.generateToken()
        return "token \(token.count) bytes"
    }

    /// The Apple-signed JWS that could travel as an Aggregated Claim
    /// (Core Section 5.6.2). Outside TestFlight and the App Store it may not
    /// carry meaningful values; the environment says which.
    private func appTransaction() async throws -> String {
        let result = try await AppTransaction.shared
        let verified: String
        let transaction: AppTransaction
        switch result {
        case .verified(let value):
            verified = "verified"
            transaction = value
        case .unverified(let value, let error):
            verified = "UNVERIFIED (\(error))"
            transaction = value
        }
        var lines = [
            verified,
            "environment: \(transaction.environment.rawValue)",
            "JWS: \(result.jwsRepresentation.count) characters",
        ]
        if #available(iOS 18.4, *) {
            lines.append("appTransactionID: \(transaction.appTransactionID)")
        }
        return lines.joined(separator: "\n")
    }
}

struct ProbeView: View {
    @StateObject private var prober = Prober()

    var body: some View {
        NavigationStack {
            List {
                Button(prober.running ? "Running…" : "Run probes") {
                    Task { await prober.runAll() }
                }
                .disabled(prober.running)
                ForEach(prober.results) { result in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.name).font(.headline)
                        Text(result.outcome).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("IdP Probe")
        }
    }
}
