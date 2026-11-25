import Foundation
import GRDB
import Testing
import ThreadVaultSearch
import ThreadVaultStorage
import ThreadVaultCrypto

@Suite("SearchTests")
struct SearchTests {
    @Test("matchExpression quotes tokens")
    func matchExpression() {
        #expect(ThreadVaultSearch.matchExpression(from: "  ") == nil)
        #expect(ThreadVaultSearch.matchExpression(from: "bosutinib TCGA") == "\"bosutinib\" AND \"TCGA\"")
        #expect(ThreadVaultSearch.matchExpression(from: "hello\"world") == "\"hello\" AND \"world\"")
    }

    @Test("search finds sealed messages via plaintext FTS")
    func searchHits() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID().uuidString
        let messageID = UUID().uuidString
        try db.dbPool.write { database in
            try database.execute(
                sql: """
                INSERT INTO conversation (
                  id, provider, external_id, title, created_at, updated_at,
                  import_method, is_archived_at_source, raw_content_hash
                ) VALUES (?, 'claude', 'ext', ?, ?, ?, 'localSession', 0, ?)
                """,
                arguments: [
                    conversationID,
                    "tv1.placeholder",
                    Date(),
                    Date(),
                    String(repeating: "a", count: 64),
                ]
            )
            let message = MessageRecord(
                id: messageID,
                conversationID: conversationID,
                provider: "claude",
                externalConversationID: "ext",
                externalID: "m1",
                role: "user",
                contentMarkdown: "bosutinib pharmacokinetics overview",
                conversationTitle: "Kinase notes",
                createdAt: Date(),
                sequenceNumber: 0,
                contentHash: String(repeating: "b", count: 64)
            )
            _ = try MessageStore.upsert(message, db: database, crypto: db.crypto)
        }

        let hits = try db.dbPool.read { database in
            try ThreadVaultSearch.search(query: "bosutinib", db: database)
        }
        #expect(hits.count == 1)
        #expect(hits[0].messageID == messageID)
        #expect(hits[0].conversationID == conversationID)
        #expect(hits[0].snippet.lowercased().contains("bosutinib"))

        let conversationIDs = try db.dbPool.read { database in
            try ThreadVaultSearch.conversationIDs(matching: "pharmacokinetics", db: database)
        }
        #expect(conversationIDs == [conversationID])
    }
}
