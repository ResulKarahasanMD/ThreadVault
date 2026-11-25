import Foundation
import GRDB
import Testing
import ThreadVaultCrypto
import ThreadVaultDomain
import ThreadVaultStorage

@Suite("SecurityTests")
struct SecurityTests {
    @Test("sqlite message columns are sealed; FTS holds searchable plaintext tokens")
    func messageBodySealedAtRest() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let token = "plaintext-leak-token-\(UUID().uuidString)"
        let conversationID = UUID().uuidString
        let messageID = UUID().uuidString
        let now = Date(timeIntervalSince1970: 1_800_000_300)

        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID,
                    provider: "codex",
                    title: "Secret title \(token)",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "localSession",
                    rawContentHash: String(repeating: "a", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try MessageStore.upsert(
                MessageRecord(
                    id: messageID,
                    conversationID: conversationID,
                    provider: "codex",
                    role: "user",
                    contentMarkdown: "User said \(token)",
                    conversationTitle: "Secret title \(token)",
                    createdAt: now,
                    sequenceNumber: 0,
                    contentHash: ContentHasher.hashMessage(
                        role: .user,
                        text: "User said \(token)",
                        externalID: nil
                    ).rawValue,
                    rawJSON: Data(#"{"body":"\#(token)"}"#.utf8)
                ),
                db: database,
                crypto: db.crypto
            )
        }

        let rawTitle = try db.dbPool.read { database in
            try String.fetchOne(
                database,
                sql: "SELECT title FROM conversation WHERE id = ?",
                arguments: [conversationID]
            )
        }
        let rawBody = try db.dbPool.read { database in
            try String.fetchOne(
                database,
                sql: "SELECT content_markdown FROM message WHERE id = ?",
                arguments: [messageID]
            )
        }
        let rawJSON = try db.dbPool.read { database in
            try Data.fetchOne(
                database,
                sql: "SELECT raw_json FROM message WHERE id = ?",
                arguments: [messageID]
            )
        }

        #expect(rawTitle?.contains(token) != true)
        #expect(rawBody?.contains(token) != true)
        #expect(rawTitle?.hasPrefix(VaultCryptoBox.stringPrefix) == true)
        #expect(rawBody?.hasPrefix(VaultCryptoBox.stringPrefix) == true)
        if let rawJSON {
            #expect(db.crypto.isSealedData(rawJSON))
            #expect(!String(decoding: rawJSON, as: UTF8.self).contains(token))
        }

        let opened = try db.dbPool.read { database in
            try MessageStore.fetch(conversationID: conversationID, db: database, crypto: db.crypto)
        }
        #expect(opened.first?.contentMarkdown.contains(token) == true)

        // FTS intentionally stores plaintext tokens (ADR 0002) while message columns stay sealed.
        let ftsHits = try db.dbPool.read { database in
            try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM message_fts WHERE message_fts MATCH ?",
                arguments: ["\"\(token)\""]
            )
        }
        #expect(ftsHits == 1)
    }

    @Test("AuthOwner never encodes a credential field")
    func authOwnerCodable() throws {
        let owners: [AuthOwner] = [
            .officialCLI(path: "/usr/local/bin/codex"),
            .officialApp("ChatGPT"),
            .none,
        ]
        for owner in owners {
            let data = try JSONEncoder().encode(owner)
            let json = String(data: data, encoding: .utf8) ?? ""
            #expect(!json.lowercased().contains("password"))
            #expect(!json.lowercased().contains("token"))
            #expect(!json.lowercased().contains("secret"))
            #expect(!json.lowercased().contains("api_key"))
        }
    }

    @Test("VaultLog safeErrorDescription omits long payloads")
    func safeError() {
        struct FatError: Error, CustomStringConvertible {
            var description: String { String(repeating: "BODY", count: 200) }
        }
        let summary = VaultLog.safeErrorDescription(FatError())
        #expect(summary.count < 120)
        #expect(!summary.contains(String(repeating: "BODY", count: 50)))
    }
}
