import Foundation
import GRDB

public struct ConversationStarRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "conversation_star"

    public var conversationID: String
    public var createdAt: Date

    public init(conversationID: String, createdAt: Date = Date()) {
        self.conversationID = conversationID
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case createdAt = "created_at"
    }
}

public enum StarStore {
    public static func fetchAllIDs(db: Database) throws -> Set<String> {
        let ids = try String.fetchAll(db, sql: "SELECT conversation_id FROM conversation_star")
        return Set(ids)
    }

    public static func setStarred(_ conversationID: String, starred: Bool, db: Database) throws {
        if starred {
            try ConversationStarRecord(conversationID: conversationID).insert(db, onConflict: .ignore)
        } else {
            _ = try ConversationStarRecord.deleteOne(db, key: conversationID)
        }
    }
}
