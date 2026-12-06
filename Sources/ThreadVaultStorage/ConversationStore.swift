import Foundation
import GRDB
import ThreadVaultCrypto

public struct ConversationRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "conversation"

    public var id: String
    public var provider: String
    public var externalID: String?
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var model: String?
    public var projectID: String?
    public var workspacePath: String?
    public var repositoryURL: String?
    public var branchName: String?
    public var sourceExternalConversationID: String?
    public var sourceExternalMessageID: String?
    public var sourceLocalFilePath: String?
    public var sourceWorkspacePath: String?
    public var sourceOriginalURL: String?
    public var sourceSessionID: String?
    public var importMethod: String
    public var isArchivedAtSource: Bool
    public var rawContentHash: String

    public init(
        id: String,
        provider: String,
        externalID: String? = nil,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        model: String? = nil,
        projectID: String? = nil,
        workspacePath: String? = nil,
        repositoryURL: String? = nil,
        branchName: String? = nil,
        sourceExternalConversationID: String? = nil,
        sourceExternalMessageID: String? = nil,
        sourceLocalFilePath: String? = nil,
        sourceWorkspacePath: String? = nil,
        sourceOriginalURL: String? = nil,
        sourceSessionID: String? = nil,
        importMethod: String,
        isArchivedAtSource: Bool = false,
        rawContentHash: String
    ) {
        self.id = id
        self.provider = provider
        self.externalID = externalID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.model = model
        self.projectID = projectID
        self.workspacePath = workspacePath
        self.repositoryURL = repositoryURL
        self.branchName = branchName
        self.sourceExternalConversationID = sourceExternalConversationID
        self.sourceExternalMessageID = sourceExternalMessageID
        self.sourceLocalFilePath = sourceLocalFilePath
        self.sourceWorkspacePath = sourceWorkspacePath
        self.sourceOriginalURL = sourceOriginalURL
        self.sourceSessionID = sourceSessionID
        self.importMethod = importMethod
        self.isArchivedAtSource = isArchivedAtSource
        self.rawContentHash = rawContentHash
    }

    enum CodingKeys: String, CodingKey {
        case id
        case provider
        case externalID = "external_id"
        case title
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case model
        case projectID = "project_id"
        case workspacePath = "workspace_path"
        case repositoryURL = "repository_url"
        case branchName = "branch_name"
        case sourceExternalConversationID = "source_external_conversation_id"
        case sourceExternalMessageID = "source_external_message_id"
        case sourceLocalFilePath = "source_local_file_path"
        case sourceWorkspacePath = "source_workspace_path"
        case sourceOriginalURL = "source_original_url"
        case sourceSessionID = "source_session_id"
        case importMethod = "import_method"
        case isArchivedAtSource = "is_archived_at_source"
        case rawContentHash = "raw_content_hash"
    }

    public func richnessScore() -> Int {
        var score = title.utf8.count / 32
        if model != nil { score += 1 }
        if workspacePath != nil { score += 1 }
        if repositoryURL != nil { score += 1 }
        if sourceLocalFilePath != nil { score += 1 }
        if sourceSessionID != nil { score += 1 }
        return score
    }

    public func isRicher(than other: ConversationRecord) -> Bool {
        richnessScore() > other.richnessScore()
    }
}

public enum ConversationUpsertResult: Sendable, Equatable {
    case inserted
    case updatedExisting
    case keptExisting
}

public enum ConversationStore {
    public static func findDuplicate(of candidate: ConversationRecord, db: Database) throws -> ConversationRecord? {
        if let externalID = candidate.externalID {
            return try ConversationRecord
                .filter(Column("provider") == candidate.provider)
                .filter(Column("external_id") == externalID)
                .fetchOne(db)
        }
        return try ConversationRecord.fetchOne(db, key: candidate.id)
    }

    @discardableResult
    public static func upsert(
        _ candidate: ConversationRecord,
        db: Database,
        crypto: VaultCryptoBox
    ) throws -> ConversationUpsertResult {
        if let existing = try findDuplicate(of: candidate, db: db) {
            let existingPlain = try existing.opened(using: crypto)
            if candidate.isRicher(than: existingPlain) {
                var richer = try candidate.sealed(using: crypto)
                richer.id = existing.id
                try richer.update(db)
                return .updatedExisting
            }
            // Not richer, but a re-parsed source can still be newer: appended messages move
            // `updatedAt` (recency order), and a renamed session changes the title at the
            // same richness. A poorer candidate never replaces the title.
            var merged = existingPlain
            if candidate.updatedAt > existingPlain.updatedAt {
                merged.updatedAt = candidate.updatedAt
            }
            if !existingPlain.isRicher(than: candidate),
               candidate.updatedAt >= existingPlain.updatedAt,
               !candidate.title.isEmpty
            {
                merged.title = candidate.title
            }
            guard merged != existingPlain else { return .keptExisting }
            try merged.sealed(using: crypto).update(db)
            return .updatedExisting
        }
        try candidate.sealed(using: crypto).insert(db)
        return .inserted
    }

    public static func fetchAll(db: Database, crypto: VaultCryptoBox) throws -> [ConversationRecord] {
        try ConversationRecord
            .order(Column("updated_at").desc)
            .fetchAll(db)
            .map { try $0.opened(using: crypto) }
    }

    public static func fetch(id: String, db: Database, crypto: VaultCryptoBox) throws -> ConversationRecord? {
        try ConversationRecord.fetchOne(db, key: id)?.opened(using: crypto)
    }

    public static func fetch(provider: String, db: Database, crypto: VaultCryptoBox) throws -> [ConversationRecord] {
        try ConversationRecord
            .filter(Column("provider") == provider)
            .order(Column("updated_at").desc)
            .fetchAll(db)
            .map { try $0.opened(using: crypto) }
    }

    public static func countByProvider(db: Database) throws -> [String: Int] {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT provider, COUNT(*) AS c FROM conversation GROUP BY provider"
        )
        var result: [String: Int] = [:]
        for row in rows {
            if let provider: String = row["provider"], let count: Int = row["c"] {
                result[provider] = count
            }
        }
        return result
    }

    public static func touch(id: String, updatedAt: Date, db: Database) throws {
        try db.execute(
            sql: "UPDATE conversation SET updated_at = ? WHERE id = ?",
            arguments: [updatedAt, id]
        )
    }
}
