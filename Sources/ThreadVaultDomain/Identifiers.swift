import Foundation

/// Typed identifiers — never bare `UUID`/`String` in public domain signatures.
public protocol ThreadVaultID: RawRepresentable, Hashable, Sendable, Codable
where RawValue == UUID {
    init(rawValue: UUID)
}

extension ThreadVaultID {
    public init() {
        self.init(rawValue: UUID())
    }

    public init(_ rawValue: UUID) {
        self.init(rawValue: rawValue)
    }

    /// Deterministic ID from a seed (first 128 bits of its SHA-256), for importers that
    /// must produce the same row IDs every time they parse the same transcript.
    public static func derived(fromSeed seed: String) -> Self {
        let hex = Array(ContentHasher.hash(seed).rawValue)
        let formatted = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32]
            .map { String(hex[$0]) }
            .joined(separator: "-")
        guard let uuid = UUID(uuidString: formatted) else {
            preconditionFailure("SHA-256 hex always forms a UUID")
        }
        return Self(rawValue: uuid)
    }
}

public struct ProviderAccountID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

public struct ConversationID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

public struct MessageID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

public struct ToolCallID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }

    /// Deterministic ID so re-importing a transcript updates its tool calls instead of
    /// adding copies. `ordinal` is the call's position in its transcript.
    public static func derived(messageID: MessageID, ordinal: Int) -> ToolCallID {
        derived(fromSeed: "toolCall.\(messageID.rawValue.uuidString).\(ordinal)")
    }
}

public struct AttachmentID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

public struct CodeArtifactID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

public struct ProjectID: ThreadVaultID {
    public let rawValue: UUID
    public init(rawValue: UUID) { self.rawValue = rawValue }
}

/// Opaque SHA-256 hex digest (64 lowercase hex chars).
public struct ContentHash: Hashable, Sendable, Codable, RawRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue.lowercased()
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }
}
