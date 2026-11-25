import Foundation
import GRDB

public enum AttachmentStore {
    public static func fetch(conversationID: String, db: Database) throws -> [AttachmentRecord] {
        try AttachmentRecord
            .filter(Column("conversation_id") == conversationID)
            .order(Column("filename").asc)
            .fetchAll(db)
    }

    public static func count(conversationID: String, db: Database) throws -> Int {
        try AttachmentRecord
            .filter(Column("conversation_id") == conversationID)
            .fetchCount(db)
    }
}
