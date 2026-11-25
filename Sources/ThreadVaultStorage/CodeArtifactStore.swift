import Foundation
import GRDB

public enum CodeArtifactStore {
    public static func fetch(conversationID: String, db: Database) throws -> [CodeArtifactRecord] {
        try CodeArtifactRecord.fetchAll(
            db,
            sql: """
            SELECT a.*
            FROM code_artifact a
            INNER JOIN message m ON m.id = a.message_id
            WHERE a.conversation_id = ?
            ORDER BY m.sequence_number ASC, a.rowid ASC
            """,
            arguments: [conversationID]
        )
    }

    public static func count(conversationID: String, db: Database) throws -> Int {
        try Int.fetchOne(
            db,
            sql: """
            SELECT COUNT(*)
            FROM code_artifact
            WHERE conversation_id = ?
            """,
            arguments: [conversationID]
        ) ?? 0
    }
}
