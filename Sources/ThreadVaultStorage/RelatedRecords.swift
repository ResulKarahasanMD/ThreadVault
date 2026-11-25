import Foundation
import GRDB

public struct ToolCallRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "tool_call"

    public var id: String
    public var messageID: String
    public var toolName: String
    public var argumentsJSON: Data
    public var resultJSON: Data?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var exitCode: Int?

    public init(
        id: String,
        messageID: String,
        toolName: String,
        argumentsJSON: Data,
        resultJSON: Data? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        exitCode: Int? = nil
    ) {
        self.id = id
        self.messageID = messageID
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.resultJSON = resultJSON
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
    }

    enum CodingKeys: String, CodingKey {
        case id
        case messageID = "message_id"
        case toolName = "tool_name"
        case argumentsJSON = "arguments_json"
        case resultJSON = "result_json"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case exitCode = "exit_code"
    }
}

public struct AttachmentRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "attachment"

    public var id: String
    public var conversationID: String
    public var messageID: String
    public var filename: String
    public var mimeType: String
    public var size: Int64
    public var contentHash: String
    public var localObjectPath: String
    public var originalSource: String

    public init(
        id: String,
        conversationID: String,
        messageID: String,
        filename: String,
        mimeType: String,
        size: Int64,
        contentHash: String,
        localObjectPath: String,
        originalSource: String
    ) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.contentHash = contentHash
        self.localObjectPath = localObjectPath
        self.originalSource = originalSource
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case filename
        case mimeType = "mime_type"
        case size
        case contentHash = "content_hash"
        case localObjectPath = "local_object_path"
        case originalSource = "original_source"
    }
}

public struct CodeArtifactRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "code_artifact"

    public var id: String
    public var conversationID: String
    public var messageID: String
    public var repositoryPath: String?
    public var filePath: String
    public var operation: String
    public var beforeHash: String?
    public var afterHash: String?
    public var unifiedDiff: String?

    public init(
        id: String,
        conversationID: String,
        messageID: String,
        repositoryPath: String? = nil,
        filePath: String,
        operation: String,
        beforeHash: String? = nil,
        afterHash: String? = nil,
        unifiedDiff: String? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.repositoryPath = repositoryPath
        self.filePath = filePath
        self.operation = operation
        self.beforeHash = beforeHash
        self.afterHash = afterHash
        self.unifiedDiff = unifiedDiff
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case repositoryPath = "repository_path"
        case filePath = "file_path"
        case operation
        case beforeHash = "before_hash"
        case afterHash = "after_hash"
        case unifiedDiff = "unified_diff"
    }
}
