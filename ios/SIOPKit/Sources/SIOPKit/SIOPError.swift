import Foundation

public enum SIOPError: Error, Equatable {
    case invalidRequest(String)
    case unsupportedResponseType(String)
    case invalidScope
    case keyGenerationFailed(String?)
    case signingFailed(String?)
    case derParsingFailed
    case invalidKey
    case invalidToken(String)
    /// The Keychain refused an operation, with the status it gave.
    case keyStore(OSStatus)
    /// A stored identity record does not decode.
    case unreadableRecord
    /// The key signs another algorithm than the request registered.
    case algorithmMismatch(requested: SigningAlgorithm, key: SigningAlgorithm)
    /// An additional claim would replace one the ID Token sets itself.
    case reservedClaim(String)
}
