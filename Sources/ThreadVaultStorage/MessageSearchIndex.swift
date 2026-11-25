import Foundation
import GRDB
import ThreadVaultCrypto

/// Maintains a plaintext FTS5 index while `message` columns stay AES-GCM sealed.
///
/// Trade-off (ADR 0002 amendment): the FTS index contains searchable plaintext tokens on disk.
/// The `message` table and CAS blobs remain sealed; searching does not decrypt the whole library.
///
/// FTS rows use the same `rowid` as `message` so DELETE triggers stay simple (FTS5 deletes by rowid).
public enum MessageSearchIndex {
    public static let rebuildFlagKey = "message_fts_rebuild"

    /// Upsert the FTS row for one message using plaintext fields.
    public static func index(
        messageID: String,
        contentMarkdown: String,
        conversationTitle: String,
        db: Database
    ) throws {
        guard let rowid = try Int64.fetchOne(
            db,
            sql: "SELECT rowid FROM message WHERE id = ?",
            arguments: [messageID]
        ) else {
            return
        }
        try db.execute(sql: "DELETE FROM message_fts WHERE rowid = ?", arguments: [rowid])
        try db.execute(
            sql: """
            INSERT INTO message_fts(rowid, message_id, content_markdown, conversation_title)
            VALUES (?, ?, ?, ?)
            """,
            arguments: [rowid, messageID, contentMarkdown, conversationTitle]
        )
    }

    public static func remove(messageID: String, db: Database) throws {
        guard let rowid = try Int64.fetchOne(
            db,
            sql: "SELECT rowid FROM message WHERE id = ?",
            arguments: [messageID]
        ) else {
            return
        }
        try db.execute(sql: "DELETE FROM message_fts WHERE rowid = ?", arguments: [rowid])
    }

    /// Rebuild from sealed `message` rows when migration left a rebuild flag.
    public static func rebuildIfNeeded(dbPool: DatabasePool, crypto: VaultCryptoBox) throws {
        let needed = try dbPool.read { db -> Bool in
            guard try tableExists("schema_meta", db: db) else { return false }
            let flag = try String.fetchOne(
                db,
                sql: "SELECT value FROM schema_meta WHERE key = ?",
                arguments: [rebuildFlagKey]
            )
            return flag == "1"
        }
        guard needed else { return }

        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM message_fts")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT rowid, id, content_markdown, conversation_title FROM message"
            )
            for row in rows {
                let rowid: Int64 = row["rowid"]
                let id: String = row["id"]
                let sealedBody: String = row["content_markdown"]
                let sealedTitle: String = row["conversation_title"]
                let body = try crypto.openString(sealedBody)
                let title = try crypto.openString(sealedTitle)
                try db.execute(
                    sql: """
                    INSERT INTO message_fts(rowid, message_id, content_markdown, conversation_title)
                    VALUES (?, ?, ?, ?)
                    """,
                    arguments: [rowid, id, body, title]
                )
            }
            try db.execute(
                sql: """
                INSERT INTO schema_meta(key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """,
                arguments: [rebuildFlagKey, "0"]
            )
        }
    }

    private static func tableExists(_ name: String, db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
            SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?
            """,
            arguments: [name]
        ) != nil
    }
}
