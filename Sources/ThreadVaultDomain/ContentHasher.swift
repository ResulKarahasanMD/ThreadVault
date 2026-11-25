import CryptoKit
import Foundation

/// Pure content hashing — no I/O. Used for dedup keys and CAS object names.
public enum ContentHasher: Sendable {
    /// Canonical form: `role|text|externalID` (empty string when externalID is nil).
    public static func canonicalMessagePayload(
        role: MessageRole,
        text: String,
        externalID: String?
    ) -> String {
        "\(role.description)|\(text)|\(externalID ?? "")"
    }

    public static func hashMessage(
        role: MessageRole,
        text: String,
        externalID: String?
    ) -> ContentHash {
        hash(canonicalMessagePayload(role: role, text: text, externalID: externalID))
    }

    public static func hash(_ string: String) -> ContentHash {
        hash(Data(string.utf8))
    }

    public static func hash(_ data: Data) -> ContentHash {
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ContentHash(hex)
    }
}
