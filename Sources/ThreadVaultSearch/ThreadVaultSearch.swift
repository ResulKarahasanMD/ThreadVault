import Foundation
import GRDB
import ThreadVaultDomain
import ThreadVaultStorage

/// FTS5 query helpers over the plaintext `message_fts` index.
public enum ThreadVaultSearch {
    public static let engineName = "fts5"

    public struct Hit: Sendable, Hashable {
        public var messageID: String
        public var conversationID: String
        public var provider: String
        public var title: String
        public var snippet: String

        public init(
            messageID: String,
            conversationID: String,
            provider: String,
            title: String,
            snippet: String
        ) {
            self.messageID = messageID
            self.conversationID = conversationID
            self.provider = provider
            self.title = title
            self.snippet = snippet
        }
    }

    /// Sanitize user input into a safe FTS5 MATCH expression (AND of quoted tokens).
    public static func matchExpression(from raw: String) -> String? {
        let tokens = raw
            .split { $0.isWhitespace || "\"'*(){}[]:^".contains($0) }
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"" }.joined(separator: " AND ")
    }

    public static func search(
        query: String,
        db: Database,
        limit: Int = 50
    ) throws -> [Hit] {
        guard let match = matchExpression(from: query) else { return [] }
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT
              f.message_id AS message_id,
              m.conversation_id AS conversation_id,
              m.provider AS provider,
              f.conversation_title AS title,
              snippet(message_fts, 1, '«', '»', '…', 12) AS snippet
            FROM message_fts AS f
            JOIN message AS m ON m.id = f.message_id
            WHERE message_fts MATCH ?
            ORDER BY rank
            LIMIT ?
            """,
            arguments: [match, max(1, limit)]
        )
        return rows.map { row in
            Hit(
                messageID: row["message_id"],
                conversationID: row["conversation_id"],
                provider: row["provider"],
                title: row["title"],
                snippet: row["snippet"]
            )
        }
    }

    public static func conversationIDs(
        matching query: String,
        db: Database,
        limit: Int = 200
    ) throws -> [String] {
        let hits = try search(query: query, db: db, limit: limit)
        var seen = Set<String>()
        var ordered: [String] = []
        for hit in hits where seen.insert(hit.conversationID).inserted {
            ordered.append(hit.conversationID)
        }
        return ordered
    }
}
