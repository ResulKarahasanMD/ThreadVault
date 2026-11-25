import Foundation
import GRDB
import Testing
import ThreadVaultCrypto
import ThreadVaultDomain
import ThreadVaultStorage

@Suite("DedupTests")
struct DedupTests {
    @Test("re-importing the same external message yields one row")
    func externalDedup() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }
        let crypto = db.crypto

        let conversationID = try insertConversation(
            db: db,
            provider: "codex",
            externalID: "sess-1",
            title: "Dedup"
        )

        let first = makeMessage(
            conversationID: conversationID,
            provider: "codex",
            externalConversationID: "sess-1",
            externalID: "m-1",
            text: "hello",
            rawJSON: Data(#"{"id":"m-1"}"#.utf8)
        )
        let second = makeMessage(
            conversationID: conversationID,
            provider: "codex",
            externalConversationID: "sess-1",
            externalID: "m-1",
            text: "hello",
            rawJSON: nil // poorer
        )

        let r1 = try db.dbPool.write { try MessageStore.upsert(first, db: $0, crypto: crypto) }
        let r2 = try db.dbPool.write { try MessageStore.upsert(second, db: $0, crypto: crypto) }
        let count = try db.dbPool.read { try MessageRecord.fetchCount($0) }

        #expect(r1 == .inserted)
        #expect(r2 == .keptExisting)
        #expect(count == 1)
    }

    @Test("richer re-import updates the existing row in place")
    func richerWins() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }
        let crypto = db.crypto

        let conversationID = try insertConversation(
            db: db,
            provider: "chatgpt",
            externalID: "c-1",
            title: "Branch"
        )

        let poor = makeMessage(
            conversationID: conversationID,
            provider: "chatgpt",
            externalConversationID: "c-1",
            externalID: "n-1",
            text: "hi",
            rawJSON: nil,
            model: nil
        )
        let rich = makeMessage(
            conversationID: conversationID,
            provider: "chatgpt",
            externalConversationID: "c-1",
            externalID: "n-1",
            text: "hi",
            rawJSON: Data(#"{"full":true}"#.utf8),
            model: "gpt-4o"
        )

        _ = try db.dbPool.write { try MessageStore.upsert(poor, db: $0, crypto: crypto) }
        let result = try db.dbPool.write { try MessageStore.upsert(rich, db: $0, crypto: crypto) }
        let loaded = try db.dbPool.read { database in
            try MessageStore.findDuplicate(of: rich, db: database)?.opened(using: crypto)
        }

        #expect(result == .updatedExisting)
        #expect(loaded?.model == "gpt-4o")
        #expect(loaded?.rawJSON == Data(#"{"full":true}"#.utf8))
        #expect(loaded?.id == poor.id) // stable PK
    }

    @Test("hash dedup applies when external IDs are absent")
    func hashDedup() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }
        let crypto = db.crypto

        let conversationID = try insertConversation(
            db: db,
            provider: "ollama",
            externalID: nil,
            title: "Local"
        )
        let hash = ContentHasher.hashMessage(role: .user, text: "ping", externalID: nil).rawValue
        let a = makeMessage(
            conversationID: conversationID,
            provider: "ollama",
            externalConversationID: nil,
            externalID: nil,
            text: "ping",
            contentHash: hash,
            sequenceNumber: 0
        )
        let b = makeMessage(
            conversationID: conversationID,
            provider: "ollama",
            externalConversationID: nil,
            externalID: nil,
            text: "ping",
            contentHash: hash,
            sequenceNumber: 0
        )

        _ = try db.dbPool.write { try MessageStore.upsert(a, db: $0, crypto: crypto) }
        let result = try db.dbPool.write { try MessageStore.upsert(b, db: $0, crypto: crypto) }
        #expect(result == .keptExisting)
        #expect(try db.dbPool.read { try MessageRecord.fetchCount($0) } == 1)
    }
}

@Suite("StorageCASFTSTests")
struct StorageCASFTSTests {
    @Test("CAS stores under Objects/ab/cd/<sha256> and is idempotent")
    func casLayout() throws {
        let paths = try AppSupportPaths.temporary()
        defer { try? FileManager.default.removeItem(at: paths.rootDirectory) }
        let crypto = VaultCryptoBox.ephemeral()
        let store = ContentAddressedStore(paths: paths, crypto: crypto)
        let payload = Data("attachment-bytes".utf8)

        let hash1 = try store.put(payload)
        let hash2 = try store.put(payload)
        let url = try store.objectURL(for: hash1)

        #expect(hash1 == hash2)
        #expect(url.pathComponents.suffix(3).map(\.self).joined(separator: "/").contains(hash1.rawValue))
        let ab = String(hash1.rawValue.prefix(2))
        let cd = String(hash1.rawValue.dropFirst(2).prefix(2))
        #expect(url.path.contains("/\(ab)/\(cd)/\(hash1.rawValue)"))
        #expect(try store.data(for: hash1) == payload)
        let onDisk = try Data(contentsOf: url)
        #expect(crypto.isSealedData(onDisk))
        #expect(!String(decoding: onDisk, as: UTF8.self).contains("attachment-bytes"))
    }

    @Test("FTS5 indexes plaintext while message body stays sealed")
    func ftsIndexesPlaintext() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }
        let crypto = db.crypto

        let conversationID = try insertConversation(
            db: db,
            provider: "claude",
            externalID: "x",
            title: "TCGA LUAD Study"
        )
        let message = makeMessage(
            conversationID: conversationID,
            provider: "claude",
            externalConversationID: "x",
            externalID: "m",
            text: "Analyze bosutinib dose response curves",
            conversationTitle: "TCGA LUAD Study"
        )
        _ = try db.dbPool.write { try MessageStore.upsert(message, db: $0, crypto: crypto) }

        let bodyHits = try db.dbPool.read { database in
            try Int.fetchOne(
                database,
                sql: """
                SELECT COUNT(*) FROM message_fts
                WHERE message_fts MATCH ?
                """,
                arguments: ["bosutinib"]
            )
        }
        let titleHits = try db.dbPool.read { database in
            try Int.fetchOne(
                database,
                sql: """
                SELECT COUNT(*) FROM message_fts
                WHERE message_fts MATCH ?
                """,
                arguments: ["TCGA"]
            )
        }
        #expect(bodyHits == 1)
        #expect(titleHits == 1)

        let storedBody = try db.dbPool.read { database in
            try String.fetchOne(
                database,
                sql: "SELECT content_markdown FROM message WHERE id = ?",
                arguments: [message.id]
            )
        }
        #expect(storedBody?.hasPrefix(VaultCryptoBox.stringPrefix) == true)
        #expect(storedBody?.contains("bosutinib") != true)

        let opened = try db.dbPool.read { database in
            try MessageStore.fetch(conversationID: conversationID, db: database, crypto: crypto)
        }
        #expect(opened.first?.contentMarkdown.contains("bosutinib") == true)
    }

    @Test("deleting a message removes its FTS row")
    func ftsContentlessDelete() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }
        let crypto = db.crypto

        let conversationID = try insertConversation(
            db: db,
            provider: "codex",
            externalID: "s",
            title: "DeleteMe"
        )
        let message = makeMessage(
            conversationID: conversationID,
            provider: "codex",
            externalConversationID: "s",
            externalID: "gone",
            text: "ephemeral zebra token",
            conversationTitle: "DeleteMe"
        )
        _ = try db.dbPool.write { try MessageStore.upsert(message, db: $0, crypto: crypto) }
        let before = try db.dbPool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM message_fts") }
        try db.dbPool.write { database in
            try database.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [message.id])
        }
        let after = try db.dbPool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM message_fts") }
        #expect(before == 1)
        #expect(after == 0)
    }
}

// MARK: - Helpers

private func insertConversation(
    db: AppDatabase,
    provider: String,
    externalID: String?,
    title: String
) throws -> String {
    let id = UUID().uuidString
    let sealedTitle = try db.crypto.sealString(title)
    try db.dbPool.write { database in
        try database.execute(
            sql: """
            INSERT INTO conversation (
              id, provider, external_id, title, created_at, updated_at,
              import_method, is_archived_at_source, raw_content_hash
            ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
            """,
            arguments: [
                id,
                provider,
                externalID,
                sealedTitle,
                Date(timeIntervalSince1970: 1),
                Date(timeIntervalSince1970: 2),
                "localSession",
                ContentHasher.hash(title).rawValue,
            ]
        )
    }
    return id
}

private func makeMessage(
    conversationID: String,
    provider: String,
    externalConversationID: String?,
    externalID: String?,
    text: String,
    conversationTitle: String = "Title",
    rawJSON: Data? = nil,
    model: String? = nil,
    contentHash: String? = nil,
    sequenceNumber: Int = 0
) -> MessageRecord {
    let role = "user"
    let hash = contentHash ?? ContentHasher.hashMessage(
        role: .user,
        text: text,
        externalID: externalID
    ).rawValue
    return MessageRecord(
        id: UUID().uuidString,
        conversationID: conversationID,
        provider: provider,
        externalConversationID: externalConversationID,
        externalID: externalID,
        role: role,
        contentMarkdown: text,
        conversationTitle: conversationTitle,
        createdAt: Date(timeIntervalSince1970: 10),
        model: model,
        sequenceNumber: sequenceNumber,
        contentHash: hash,
        rawJSON: rawJSON
    )
}
