import Foundation
import ThreadVaultDomain

/// Capability flags that gate UI actions — never show Continue without `.continueConversation`.
public struct AdapterCapabilities: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let bulkImport = AdapterCapabilities(rawValue: 1 << 0)
    public static let incrementalImport = AdapterCapabilities(rawValue: 1 << 1)
    public static let liveWatch = AdapterCapabilities(rawValue: 1 << 2)
    public static let continueConversation = AdapterCapabilities(rawValue: 1 << 3)
    public static let streaming = AdapterCapabilities(rawValue: 1 << 4)
    public static let attachments = AdapterCapabilities(rawValue: 1 << 5)
    public static let toolCalls = AdapterCapabilities(rawValue: 1 << 6)
    public static let codeDiffs = AdapterCapabilities(rawValue: 1 << 7)
    public static let branching = AdapterCapabilities(rawValue: 1 << 8)
    public static let openOriginal = AdapterCapabilities(rawValue: 1 << 9)
    public static let deleteAtSource = AdapterCapabilities(rawValue: 1 << 10)
    public static let exportAtSource = AdapterCapabilities(rawValue: 1 << 11)
}

public enum AdapterError: Error, Sendable, Equatable {
    case unsupported(operation: String)
    case unavailable(reason: String)
    case notImplemented
    case invalidLocator(String)
}

/// A filesystem or logical source an adapter can import from.
public struct DiscoveredSource: Sendable, Hashable, Codable {
    public var sourceKey: String
    public var displayName: String
    public var path: URL?
    public var lastModified: Date?
    public var estimatedBytes: Int64?

    public init(
        sourceKey: String,
        displayName: String,
        path: URL? = nil,
        lastModified: Date? = nil,
        estimatedBytes: Int64? = nil
    ) {
        self.sourceKey = sourceKey
        self.displayName = displayName
        self.path = path
        self.lastModified = lastModified
        self.estimatedBytes = estimatedBytes
    }
}

/// Incremental cursor owned by the adapter (persisted via storage checkpoints).
public struct ImportCheckpoint: Sendable, Hashable, Codable {
    public var adapterID: String
    public var sourceKey: String
    public var cursor: String?
    public var lastRunAt: Date?
    public var lastError: String?

    public init(
        adapterID: String,
        sourceKey: String,
        cursor: String? = nil,
        lastRunAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.adapterID = adapterID
        self.sourceKey = sourceKey
        self.cursor = cursor
        self.lastRunAt = lastRunAt
        self.lastError = lastError
    }
}

public struct ImportProgress: Sendable, Hashable, Codable {
    public var discovered: Int
    public var parsed: Int
    public var inserted: Int
    public var skipped: Int
    public var quarantined: Int

    public static let zero = ImportProgress(
        discovered: 0,
        parsed: 0,
        inserted: 0,
        skipped: 0,
        quarantined: 0
    )

    public init(
        discovered: Int = 0,
        parsed: Int = 0,
        inserted: Int = 0,
        skipped: Int = 0,
        quarantined: Int = 0
    ) {
        self.discovered = discovered
        self.parsed = parsed
        self.inserted = inserted
        self.skipped = skipped
        self.quarantined = quarantined
    }
}

/// One turn in a ThreadVault-owned chat history (e.g. Ollama).
public struct OutgoingChatMessage: Sendable, Hashable, Codable {
    public var role: MessageRole
    public var content: String

    public init(role: MessageRole, content: String) {
        self.role = role
        self.content = content
    }
}

/// User prompt for live CLI/HTTP continue.
public struct OutgoingPrompt: Sendable, Hashable, Codable {
    public var text: String
    public var model: String?
    public var workingDirectory: URL?
    /// Prior turns owned by ThreadVault (Ollama and similar). Not used by CLI resume adapters.
    public var priorMessages: [OutgoingChatMessage]

    public init(
        text: String,
        model: String? = nil,
        workingDirectory: URL? = nil,
        priorMessages: [OutgoingChatMessage] = []
    ) {
        self.text = text
        self.model = model
        self.workingDirectory = workingDirectory
        self.priorMessages = priorMessages
    }
}

/// Malformed source record — quarantine, don't crash the run.
public struct QuarantineEvent: Sendable, Hashable {
    public var adapterID: String
    public var sourceFile: String?
    public var sourceLineNumber: Int?
    public var sourceOffset: Int?
    public var errorDescription: String
    public var rawBytes: Data

    public init(
        adapterID: String,
        sourceFile: String? = nil,
        sourceLineNumber: Int? = nil,
        sourceOffset: Int? = nil,
        errorDescription: String,
        rawBytes: Data
    ) {
        self.adapterID = adapterID
        self.sourceFile = sourceFile
        self.sourceLineNumber = sourceLineNumber
        self.sourceOffset = sourceOffset
        self.errorDescription = errorDescription
        self.rawBytes = rawBytes
    }
}
