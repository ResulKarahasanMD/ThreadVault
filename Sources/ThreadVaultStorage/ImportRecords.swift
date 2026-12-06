import Foundation
import GRDB

/// Incremental import cursor per adapter source.
public struct ImportCheckpointRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "import_checkpoint"

    public var adapterID: String
    public var sourceKey: String
    public var cursor: String?
    public var lastRunAt: Date?
    public var lastError: String?
    /// Importer-owned change fingerprint (mtime + size) of the source; `cursor` stays the
    /// adapter's own resume position.
    public var sourceFingerprint: String?

    public init(
        adapterID: String,
        sourceKey: String,
        cursor: String? = nil,
        lastRunAt: Date? = nil,
        lastError: String? = nil,
        sourceFingerprint: String? = nil
    ) {
        self.adapterID = adapterID
        self.sourceKey = sourceKey
        self.cursor = cursor
        self.lastRunAt = lastRunAt
        self.lastError = lastError
        self.sourceFingerprint = sourceFingerprint
    }

    enum CodingKeys: String, CodingKey {
        case adapterID = "adapter_id"
        case sourceKey = "source_key"
        case cursor
        case lastRunAt = "last_run_at"
        case lastError = "last_error"
        case sourceFingerprint = "source_fingerprint"
    }
}

/// Malformed record held aside so the import run can continue.
public struct ImportQuarantineRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "import_quarantine"

    public var id: String
    public var adapterID: String
    public var sourceFile: String?
    public var sourceLineNumber: Int?
    public var sourceOffset: Int?
    public var error: String
    public var rawBytes: Data
    public var createdAt: Date
    public var retriedAt: Date?

    public init(
        id: String = UUID().uuidString,
        adapterID: String,
        sourceFile: String? = nil,
        sourceLineNumber: Int? = nil,
        sourceOffset: Int? = nil,
        error: String,
        rawBytes: Data,
        createdAt: Date = Date(),
        retriedAt: Date? = nil
    ) {
        self.id = id
        self.adapterID = adapterID
        self.sourceFile = sourceFile
        self.sourceLineNumber = sourceLineNumber
        self.sourceOffset = sourceOffset
        self.error = error
        self.rawBytes = rawBytes
        self.createdAt = createdAt
        self.retriedAt = retriedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case adapterID = "adapter_id"
        case sourceFile = "source_file"
        case sourceLineNumber = "source_line_number"
        case sourceOffset = "source_offset"
        case error
        case rawBytes = "raw_bytes"
        case createdAt = "created_at"
        case retriedAt = "retried_at"
    }
}
