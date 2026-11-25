import Foundation

public enum CryptoError: Error, Sendable, Equatable {
    case keychainFailed(OSStatus)
    case keyMissing
    case invalidKeyLength(Int)
    case sealingFailed
    case openingFailed
    case invalidEnvelope
    case utf8DecodingFailed
}
