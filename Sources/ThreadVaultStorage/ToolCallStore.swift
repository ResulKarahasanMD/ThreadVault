import Foundation
import GRDB

public enum ToolCallStore {
    public static func fetch(conversationID: String, db: Database) throws -> [ToolCallRecord] {
        try ToolCallRecord.fetchAll(
            db,
            sql: """
            SELECT t.*
            FROM tool_call t
            INNER JOIN message m ON m.id = t.message_id
            WHERE m.conversation_id = ?
            ORDER BY COALESCE(t.started_at, m.created_at) ASC, t.rowid ASC
            """,
            arguments: [conversationID]
        )
    }

    public static func count(conversationID: String, db: Database) throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*)
            FROM tool_call t
            INNER JOIN message m ON m.id = t.message_id
            WHERE m.conversation_id = ?
            """,
            arguments: [conversationID]
        ) ?? 0
    }
}
