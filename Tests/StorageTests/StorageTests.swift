import Foundation
import GRDB
import Testing
import ThreadVaultDomain
import ThreadVaultStorage

@Suite("StorageTests")
struct StorageTests {
    @Test("opens temporary database with WAL and foreign keys")
    func openTemporary() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let journalMode = try db.dbPool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode")
        }
        let foreignKeys = try db.dbPool.read { db in
            try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
        }
        #expect(journalMode?.lowercased() == "wal")
        #expect(foreignKeys == 1)
        #expect(ThreadVaultStorage.schemaVersion == 5)
    }

    @Test("paths never embed a hardcoded username segment beyond home resolution")
    func pathsUseHome() throws {
        let live = try AppSupportPaths.live()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(live.rootDirectory.path.hasPrefix(home))
        #expect(live.databaseURL.lastPathComponent == "threadvault.sqlite")
        #expect(live.objectsDirectory.lastPathComponent == "Objects")
    }

    @Test("checkpoint upsert and quarantine retain raw bytes")
    func checkpointAndQuarantine() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let checkpoint = ImportCheckpointRecord(
            adapterID: "Codex",
            sourceKey: "sessions",
            cursor: "2026-07-23T00:00:00Z",
            lastRunAt: Date(timeIntervalSince1970: 1_000),
            lastError: nil
        )
        let quarantine = ImportQuarantineRecord(
            adapterID: "Codex",
            sourceFile: "rollout.jsonl",
            sourceLineNumber: 42,
            sourceOffset: 9001,
            error: "unexpected token",
            rawBytes: Data([0x7B, 0x00, 0x7D]), // non-UTF8-ish payload retained
            createdAt: Date(timeIntervalSince1970: 1_001)
        )

        try db.dbPool.write { database in
            try checkpoint.insert(database)
            try quarantine.insert(database)
        }

        let loadedCheckpoint = try db.dbPool.read { database in
            try ImportCheckpointRecord.fetchOne(
                database,
                key: ["adapter_id": "Codex", "source_key": "sessions"]
            )
        }
        let loadedQuarantine = try db.dbPool.read { database in
            try ImportQuarantineRecord.fetchOne(database, key: quarantine.id)
        }

        #expect(loadedCheckpoint?.cursor == "2026-07-23T00:00:00Z")
        #expect(loadedQuarantine?.rawBytes == Data([0x7B, 0x00, 0x7D]))
        #expect(loadedQuarantine?.sourceLineNumber == 42)
    }

    @Test("QuarantineStore opens sealed rows, previews, and deletes")
    func quarantineStoreRoundTrip() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let record = try ImportQuarantineRecord(
            adapterID: "Kimi",
            sourceFile: "/tmp/wire.jsonl",
            sourceLineNumber: 7,
            error: "invalid JSONL line",
            rawBytes: Data(#"{not-valid-json"#.utf8)
        ).sealed(using: db.crypto)

        try db.dbPool.write { database in
            try record.insert(database)
        }

        let opened = try db.dbPool.read { database in
            try QuarantineStore.fetchAll(db: database, crypto: db.crypto)
        }
        #expect(opened.count == 1)
        #expect(opened[0].adapterID == "Kimi")
        #expect(String(data: opened[0].rawBytes, encoding: .utf8) == #"{not-valid-json"#)
        #expect(QuarantineStore.preview(of: opened[0].rawBytes).contains("not-valid"))

        try db.dbPool.write { database in
            try QuarantineStore.delete(id: record.id, db: database)
        }
        let remaining = try db.dbPool.read { database in
            try QuarantineStore.count(db: database)
        }
        #expect(remaining == 0)
    }

    @Test("stars and saved filters persist")
    func starsAndSavedFilters() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID().uuidString
        let now = Date(timeIntervalSince1970: 1_800_000_200)
        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID,
                    provider: "codex",
                    title: "Star me",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "localSession",
                    rawContentHash: String(repeating: "a", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try StarStore.setStarred(conversationID, starred: true, db: database)
            try SavedFilterStore.insert(
                SavedFilterRecord(
                    name: "Exports bookmark",
                    kind: "smartCollection",
                    payload: "exports"
                ),
                db: database
            )
        }

        let stars = try db.dbPool.read { try StarStore.fetchAllIDs(db: $0) }
        let filters = try db.dbPool.read { try SavedFilterStore.fetchAll(db: $0) }
        #expect(stars == [conversationID])
        #expect(filters.count == 1)
        #expect(filters[0].name == "Exports bookmark")

        try db.dbPool.write { database in
            try StarStore.setStarred(conversationID, starred: false, db: database)
            try SavedFilterStore.delete(id: filters[0].id, db: database)
        }
        #expect(try db.dbPool.read { try StarStore.fetchAllIDs(db: $0) }.isEmpty)
        #expect(try db.dbPool.read { try SavedFilterStore.fetchAll(db: $0) }.isEmpty)
    }

    @Test("ToolCallStore fetches tools linked to conversation messages")
    func toolCallStoreFetch() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID().uuidString
        let messageID = UUID().uuidString
        let now = Date(timeIntervalSince1970: 1_800_000_400)
        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID,
                    provider: "codex",
                    title: "Tools",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "localSession",
                    rawContentHash: String(repeating: "c", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try MessageStore.upsert(
                MessageRecord(
                    id: messageID,
                    conversationID: conversationID,
                    provider: "codex",
                    role: "assistant",
                    contentMarkdown: "running",
                    conversationTitle: "Tools",
                    createdAt: now,
                    sequenceNumber: 0,
                    contentHash: String(repeating: "d", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try ToolCallRecord(
                id: UUID().uuidString,
                messageID: messageID,
                toolName: "Bash",
                argumentsJSON: Data(#"{"command":"pwd"}"#.utf8),
                resultJSON: Data("/tmp\n".utf8),
                startedAt: now,
                finishedAt: now,
                exitCode: 0
            ).insert(database)
        }

        let tools = try db.dbPool.read { try ToolCallStore.fetch(conversationID: conversationID, db: $0) }
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "Bash")
        #expect(try db.dbPool.read { try ToolCallStore.count(conversationID: conversationID, db: $0) } == 1)
        let domain = try DomainRecordMapper.toolCall(from: tools[0])
        #expect(domain.toolName == "Bash")
        #expect(domain.exitCode == 0)
    }

    @Test("AttachmentStore fetches conversation attachments")
    func attachmentStoreFetch() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID().uuidString
        let messageID = UUID().uuidString
        let now = Date(timeIntervalSince1970: 1_800_000_500)
        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID,
                    provider: "chatgpt",
                    title: "With file",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "exportArchive",
                    rawContentHash: String(repeating: "f", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try MessageStore.upsert(
                MessageRecord(
                    id: messageID,
                    conversationID: conversationID,
                    provider: "chatgpt",
                    role: "user",
                    contentMarkdown: "see attached",
                    conversationTitle: "With file",
                    createdAt: now,
                    sequenceNumber: 0,
                    contentHash: String(repeating: "1", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try AttachmentRecord(
                id: UUID().uuidString,
                conversationID: conversationID,
                messageID: messageID,
                filename: "notes.txt",
                mimeType: "text/plain",
                size: 12,
                contentHash: String(repeating: "2", count: 64),
                localObjectPath: "/tmp/notes.txt",
                originalSource: "export"
            ).insert(database)
        }

        let attachments = try db.dbPool.read {
            try AttachmentStore.fetch(conversationID: conversationID, db: $0)
        }
        #expect(attachments.count == 1)
        #expect(attachments[0].filename == "notes.txt")
        let domain = try DomainRecordMapper.attachment(from: attachments[0])
        #expect(domain.mimeType == "text/plain")
        #expect(try db.dbPool.read { try AttachmentStore.count(conversationID: conversationID, db: $0) } == 1)
    }

    @Test("CodeArtifactStore fetches conversation diffs")
    func codeArtifactStoreFetch() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID().uuidString
        let messageID = UUID().uuidString
        let now = Date(timeIntervalSince1970: 1_800_000_600)
        let diff = """
        --- a/foo.swift
        +++ b/foo.swift
        @@ -1 +1 @@
        -old
        +new
        """
        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID,
                    provider: "codex",
                    title: "Diffs",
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
                    role: "assistant",
                    contentMarkdown: "patched",
                    conversationTitle: "Diffs",
                    createdAt: now,
                    sequenceNumber: 0,
                    contentHash: String(repeating: "b", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try CodeArtifactRecord(
                id: UUID().uuidString,
                conversationID: conversationID,
                messageID: messageID,
                repositoryPath: "/tmp/repo",
                filePath: "foo.swift",
                operation: "modify",
                unifiedDiff: diff
            ).insert(database)
        }

        let artifacts = try db.dbPool.read {
            try CodeArtifactStore.fetch(conversationID: conversationID, db: $0)
        }
        #expect(artifacts.count == 1)
        #expect(artifacts[0].filePath == "foo.swift")
        let domain = try DomainRecordMapper.codeArtifact(from: artifacts[0])
        #expect(domain.operation == .modify)
        #expect(domain.unifiedDiff == diff)
        #expect(try db.dbPool.read { try CodeArtifactStore.count(conversationID: conversationID, db: $0) } == 1)
    }

    @Test("foreign keys reject orphan messages")
    func foreignKeysEnforce() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        do {
            try db.dbPool.write { database in
                try database.execute(
                    sql: """
                    INSERT INTO message (
                      id, conversation_id, role, content_markdown, created_at,
                      sequence_number, content_hash
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        UUID().uuidString,
                        UUID().uuidString,
                        "user",
                        "hi",
                        Date(),
                        0,
                        "abc",
                    ]
                )
            }
            Issue.record("expected foreign key failure")
        } catch {
            // Expected — orphan message rejected.
        }
    }

    @Test("conversation and message fetch helpers round-trip domain mapping")
    func fetchHelpers() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID()
        let messageID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let conversation = ConversationRecord(
            id: conversationID.uuidString,
            provider: "codex",
            externalID: "ext-1",
            title: "Fetch me",
            createdAt: now,
            updatedAt: now,
            model: "gpt-5",
            workspacePath: "/tmp/project",
            sourceSessionID: "sess-1",
            importMethod: "localSession",
            rawContentHash: String(repeating: "f", count: 64)
        )
        let message = MessageRecord(
            id: messageID.uuidString,
            conversationID: conversationID.uuidString,
            provider: "codex",
            externalConversationID: "ext-1",
            role: "user",
            contentMarkdown: "hello",
            conversationTitle: "Fetch me",
            createdAt: now,
            sequenceNumber: 0,
            contentHash: String(repeating: "1", count: 64)
        )

        try db.dbPool.write { database in
            try ConversationStore.upsert(conversation, db: database, crypto: db.crypto)
            try MessageStore.upsert(message, db: database, crypto: db.crypto)
        }

        let loaded = try db.dbPool.read { database -> (Conversation, [Message], [String: Int]) in
            let records = try ConversationStore.fetchAll(db: database, crypto: db.crypto)
            #expect(records.count == 1)
            let domain = try DomainRecordMapper.conversation(from: records[0])
            let messages = try MessageStore.fetch(
                conversationID: conversationID.uuidString,
                db: database,
                crypto: db.crypto
            )
            let mapped = try messages.map { try DomainRecordMapper.message(from: $0) }
            let counts = try ConversationStore.countByProvider(db: database)
            return (domain, mapped, counts)
        }

        #expect(loaded.0.title == "Fetch me")
        #expect(loaded.0.provider == .codex)
        #expect(loaded.0.sourceLocator.sessionID == "sess-1")
        #expect(loaded.1.count == 1)
        #expect(loaded.1[0].contentMarkdown == "hello")
        #expect(loaded.2["codex"] == 1)
    }
}

