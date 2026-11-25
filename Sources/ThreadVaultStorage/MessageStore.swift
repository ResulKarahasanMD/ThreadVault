import Foundation
import GRDB
import ThreadVaultCrypto

/// Persistence row for `message`, including denormalized fields used for FTS + dedup.
public struct MessageRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "message"

    public var id: String
    public var conversationID: String
    public var provider: String
    public var externalConversationID: String?
    public var externalID: String?
    public var parentMessageID: String?
    public var role: String
    public var contentMarkdown: String
    public var conversationTitle: String
    public var createdAt: Date
    public var model: String?
    public var sequenceNumber: Int
    public var tokenPrompt: Int?
    public var tokenCompletion: Int?
    public var tokenTotal: Int?
    public var finishReason: String?
    public var contentHash: String
    public var rawJSON: Data?

    public init(
        id: String,
        conversationID: String,
        provider: String,
        externalConversationID: String? = nil,
        externalID: String? = nil,
        parentMessageID: String? = nil,
        role: String,
        contentMarkdown: String,
        conversationTitle: String,
        createdAt: Date,
        model: String? = nil,
        sequenceNumber: Int,
        tokenPrompt: Int? = nil,
        tokenCompletion: Int? = nil,
        tokenTotal: Int? = nil,
        finishReason: String? = nil,
        contentHash: String,
        rawJSON: Data? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.provider = provider
        self.externalConversationID = externalConversationID
        self.externalID = externalID
        self.parentMessageID = parentMessageID
        self.role = role
        self.contentMarkdown = contentMarkdown
        self.conversationTitle = conversationTitle
        self.createdAt = createdAt
        self.model = model
        self.sequenceNumber = sequenceNumber
        self.tokenPrompt = tokenPrompt
        self.tokenCompletion = tokenCompletion
        self.tokenTotal = tokenTotal
        self.finishReason = finishReason
        self.contentHash = contentHash
        self.rawJSON = rawJSON
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationID = "conversation_id"
        case provider
        case externalConversationID = "external_conversation_id"
        case externalID = "external_id"
        case parentMessageID = "parent_message_id"
        case role
        case contentMarkdown = "content_markdown"
        case conversationTitle = "conversation_title"
        case createdAt = "created_at"
        case model
        case sequenceNumber = "sequence_number"
        case tokenPrompt = "token_prompt"
        case tokenCompletion = "token_completion"
        case tokenTotal = "token_total"
        case finishReason = "finish_reason"
        case contentHash = "content_hash"
        case rawJSON = "raw_json"
    }

    /// Prefer rows that retain more recoverable provenance/content.
    public func richnessScore() -> Int {
        var score = 0
        if rawJSON != nil { score += 8 }
        if model != nil { score += 2 }
        if tokenTotal != nil || tokenPrompt != nil { score += 1 }
        if finishReason != nil { score += 1 }
        score += min(contentMarkdown.utf8.count / 64, 8)
        if parentMessageID != nil { score += 1 }
        return score
    }

    public func isRicher(than other: MessageRecord) -> Bool {
        let a = richnessScore()
        let b = other.richnessScore()
        if a != b { return a > b }
        // Tie-break: longer rawJSON wins; then lexicographic id stability doesn't matter.
        let aRaw = rawJSON?.count ?? 0
        let bRaw = other.rawJSON?.count ?? 0
        return aRaw > bRaw
    }
}

public enum MessageUpsertResult: Sendable, Equatable {
    case inserted
    case updatedExisting
    case keptExisting
}

public enum MessageStore {
    /// Dedup: external triple when both external IDs exist; else (conversation, hash, sequence).
    public static func findDuplicate(of candidate: MessageRecord, db: Database) throws -> MessageRecord? {
        if let externalConversationID = candidate.externalConversationID,
           let externalID = candidate.externalID
        {
            return try MessageRecord
                .filter(Column("provider") == candidate.provider)
                .filter(Column("external_conversation_id") == externalConversationID)
                .filter(Column("external_id") == externalID)
                .fetchOne(db)
        }

        return try MessageRecord
            .filter(Column("conversation_id") == candidate.conversationID)
            .filter(Column("content_hash") == candidate.contentHash)
            .filter(Column("sequence_number") == candidate.sequenceNumber)
            .fetchOne(db)
    }

    /// Insert or keep/update the richer row. Indexes plaintext into FTS in the same transaction.
    /// `candidate` is plaintext; sealed ciphertext is what lands in SQLite `message`.
    @discardableResult
    public static func upsert(
        _ candidate: MessageRecord,
        db: Database,
        crypto: VaultCryptoBox
    ) throws -> MessageUpsertResult {
        try upsertResolvingID(candidate, db: db, crypto: crypto).result
    }

    /// Same as `upsert`, but also returns the primary key the message lives under.
    /// After dedup this can differ from `candidate.id` (e.g. rows written under an older
    /// ID scheme), so child rows (tool calls, attachments, artifacts) must use it as FK.
    public static func upsertResolvingID(
        _ candidate: MessageRecord,
        db: Database,
        crypto: VaultCryptoBox
    ) throws -> (result: MessageUpsertResult, persistedID: String) {
        let result: MessageUpsertResult
        let indexedID: String
        let plainBody: String
        let plainTitle: String

        if let existing = try findDuplicate(of: candidate, db: db) {
            let existingPlain = try existing.opened(using: crypto)
            if candidate.isRicher(than: existingPlain) {
                var richer = try candidate.sealed(using: crypto)
                richer.id = existing.id // stable primary key
                try richer.update(db)
                indexedID = existing.id
                plainBody = candidate.contentMarkdown
                plainTitle = candidate.conversationTitle
                result = .updatedExisting
            } else {
                return (.keptExisting, existing.id)
            }
        } else {
            try candidate.sealed(using: crypto).insert(db)
            indexedID = candidate.id
            plainBody = candidate.contentMarkdown
            plainTitle = candidate.conversationTitle
            result = .inserted
        }

        try MessageSearchIndex.index(
            messageID: indexedID,
            contentMarkdown: plainBody,
            conversationTitle: plainTitle,
            db: db
        )
        return (result, indexedID)
    }

    public static func fetch(
        conversationID: String,
        db: Database,
        crypto: VaultCryptoBox
    ) throws -> [MessageRecord] {
        try MessageRecord
            .filter(Column("conversation_id") == conversationID)
            .order(Column("sequence_number").asc)
            .fetchAll(db)
            .map { try $0.opened(using: crypto) }
    }

    public static func count(conversationID: String, db: Database) throws -> Int {
        try MessageRecord
            .filter(Column("conversation_id") == conversationID)
            .fetchCount(db)
    }

    /// Insert or update by primary key (used for live continue persistence).
    public static func save(_ record: MessageRecord, db: Database, crypto: VaultCryptoBox) throws {
        let sealed = try record.sealed(using: crypto)
        if try MessageRecord.fetchOne(db, key: sealed.id) != nil {
            try sealed.update(db)
        } else {
            try sealed.insert(db)
        }
        try MessageSearchIndex.index(
            messageID: record.id,
            contentMarkdown: record.contentMarkdown,
            conversationTitle: record.conversationTitle,
            db: db
        )
    }
}
