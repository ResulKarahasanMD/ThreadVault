import AdapterCore
import ClaudeCodeAdapter
import Foundation
import GRDB
import Testing
import ThreadVaultDomain
import ThreadVaultImport
import ThreadVaultStorage

@Suite("ImportTests")
struct ImportTests {
    @Test("imports conversation + messages and dedups on second run")
    func importAndDedup() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let coordinator = ImportCoordinator(database: db, batchSize: 50)
        let adapter = ScriptedImportAdapter(events: makeHappyPathEvents())

        let first = try await coordinator.importEvents(
            from: adapter.importChanges(since: nil),
            adapterID: adapter.identifier
        )
        let second = try await coordinator.importEvents(
            from: adapter.importChanges(since: nil),
            adapterID: adapter.identifier
        )

        let messageCount = try await db.dbPool.read { try MessageRecord.fetchCount($0) }
        let conversationCount = try await db.dbPool.read { try ConversationRecord.fetchCount($0) }

        #expect(first.parsed >= 3)
        #expect(first.inserted >= 3)
        #expect(messageCount == 2)
        #expect(conversationCount == 1)
        #expect(second.skipped >= 2)
    }

    @Test("quarantine event persists raw bytes and run completes")
    func quarantineContinues() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let locator = SourceLocator(provider: .codex, externalConversationID: "s1", sessionID: "s1")
        let conversation = Conversation(
            id: conversationID,
            provider: .codex,
            externalID: "s1",
            title: "With quarantine",
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash("raw")
        )
        let good = Message(
            conversationID: conversationID,
            externalID: "ok",
            role: .user,
            contentMarkdown: "ok",
            createdAt: Date(timeIntervalSince1970: 3),
            sequenceNumber: 0,
            contentHash: ContentHasher.hashMessage(role: .user, text: "ok", externalID: "ok"),
            rawJSON: Data(#"{"ok":true}"#.utf8)
        )

        let events: [NormalizedEvent] = [
            .conversation(conversation),
            .quarantine(
                QuarantineEvent(
                    adapterID: "Scripted",
                    sourceFile: "rollout.jsonl",
                    sourceLineNumber: 9,
                    sourceOffset: 120,
                    errorDescription: "truncated JSON",
                    rawBytes: Data([0xFF, 0x00, 0x7B])
                )
            ),
            .message(good),
            .checkpoint(
                ImportCheckpoint(
                    adapterID: "Scripted",
                    sourceKey: "default",
                    cursor: "line:10",
                    lastRunAt: Date(timeIntervalSince1970: 4)
                )
            ),
        ]

        let coordinator = ImportCoordinator(database: db, batchSize: 10)
        let adapter = ScriptedImportAdapter(events: events)
        let progress = try await coordinator.importEvents(
            from: adapter.importChanges(since: nil),
            adapterID: adapter.identifier
        )

        let quarantineCount = try await db.dbPool.read { try ImportQuarantineRecord.fetchCount($0) }
        let messageCount = try await db.dbPool.read { try MessageRecord.fetchCount($0) }
        let checkpoint = try await coordinator.loadCheckpoint(adapterID: "Scripted", sourceKey: "default")

        #expect(progress.quarantined == 1)
        #expect(quarantineCount == 1)
        #expect(messageCount == 1)
        #expect(checkpoint?.cursor == "line:10")

        let raw = try await db.dbPool.read { database in
            try ImportQuarantineRecord.fetchAll(database).first.map {
                try $0.opened(using: db.crypto).rawBytes
            }
        }
        #expect(raw == Data([0xFF, 0x00, 0x7B]))
        let sealed = try await db.dbPool.read { database in
            try ImportQuarantineRecord.fetchAll(database).first?.rawBytes
        }
        #expect(sealed.map { db.crypto.isSealedData($0) } == true)
    }

    @Test("batches flush at configured size")
    func batchFlush() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        var events: [NormalizedEvent] = [
            .conversation(
                Conversation(
                    id: conversationID,
                    provider: .ollama,
                    externalID: "local",
                    title: "Batch",
                    createdAt: Date(timeIntervalSince1970: 1),
                    updatedAt: Date(timeIntervalSince1970: 1),
                    sourceLocator: SourceLocator(provider: .ollama, externalConversationID: "local"),
                    importMethod: .liveHTTP,
                    rawContentHash: ContentHasher.hash("b")
                )
            ),
        ]
        for i in 0..<25 {
            let text = "msg-\(i)"
            events.append(
                .message(
                    Message(
                        conversationID: conversationID,
                        externalID: "m-\(i)",
                        role: .user,
                        contentMarkdown: text,
                        createdAt: Date(timeIntervalSince1970: Double(i + 2)),
                        sequenceNumber: i,
                        contentHash: ContentHasher.hashMessage(role: .user, text: text, externalID: "m-\(i)"),
                        rawJSON: Data("{\"i\":\(i)}".utf8)
                    )
                )
            )
        }

        let coordinator = ImportCoordinator(database: db, batchSize: 10)
        let progress = try await coordinator.importEvents(
            from: ScriptedImportAdapter(events: events).importChanges(since: nil),
            adapterID: "Scripted"
        )

        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == 25)
        #expect(progress.inserted >= 25)
    }

    @Test("tool calls stored as distinct rows")
    func toolCallsDistinct() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let messageID = MessageID()
        let events: [NormalizedEvent] = [
            .conversation(
                Conversation(
                    id: conversationID,
                    provider: .codex,
                    externalID: "t1",
                    title: "Tools",
                    createdAt: Date(timeIntervalSince1970: 1),
                    updatedAt: Date(timeIntervalSince1970: 1),
                    sourceLocator: SourceLocator(provider: .codex, sessionID: "t1"),
                    importMethod: .localSession,
                    rawContentHash: ContentHasher.hash("t")
                )
            ),
            .message(
                Message(
                    id: messageID,
                    conversationID: conversationID,
                    externalID: "assistant-1",
                    role: .assistant,
                    contentMarkdown: "running",
                    createdAt: Date(timeIntervalSince1970: 2),
                    sequenceNumber: 0,
                    contentHash: ContentHasher.hashMessage(
                        role: .assistant,
                        text: "running",
                        externalID: "assistant-1"
                    ),
                    rawJSON: Data(#"{}"#.utf8)
                )
            ),
            .toolCall(
                ToolCall(
                    messageID: messageID,
                    toolName: "shell",
                    argumentsJSON: Data(#"{"cmd":"ls"}"#.utf8),
                    resultJSON: Data(#"{"out":"a"}"#.utf8),
                    exitCode: 0
                )
            ),
        ]

        let progress = try await ImportCoordinator(database: db).importEvents(
            from: ScriptedImportAdapter(events: events).importChanges(since: nil),
            adapterID: "Scripted"
        )

        #expect(progress.inserted >= 3)
        #expect(try await db.dbPool.read { try ToolCallRecord.fetchCount($0) } == 1)
        let name = try await db.dbPool.read { try String.fetchOne($0, sql: "SELECT tool_name FROM tool_call") }
        #expect(name == "shell")
    }

    @Test("Claude Code session and its resumed copy import without message id collision")
    func claudeCodeResumedSessionImports() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let source = ClaudeCodeSource(searchRoots: [claudeCodeResumeFixtures()])
        _ = try await ImportCoordinator(database: db).run(adapter: source)

        #expect(try await db.dbPool.read { try ConversationRecord.fetchCount($0) } == 2)
        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == 6)
    }

    @Test("re-importing a Claude Code session updates its tool call instead of copying it")
    func claudeCodeReimportKeepsOneToolCallRow() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let source = ClaudeCodeSource(searchRoots: [claudeCodeSampleFixtures()])
        let coordinator = ImportCoordinator(database: db)
        // Ignore checkpoints so both passes parse the file, as a re-import does.
        for _ in 0..<2 {
            _ = try await coordinator.importEvents(
                from: source.importChanges(since: nil),
                adapterID: source.identifier
            )
        }

        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == 4)
        #expect(try await db.dbPool.read { try ToolCallRecord.fetchCount($0) } == 1)
    }
}

// MARK: - Fixtures

private func claudeCodeSampleFixtures() -> URL {
    claudeCodeResumeFixtures().deletingLastPathComponent().appendingPathComponent("ClaudeCode")
}

private func claudeCodeResumeFixtures() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/ClaudeCodeResume")
}

private func makeHappyPathEvents() -> [NormalizedEvent] {
    let conversationID = ConversationID()
    let locator = SourceLocator(
        provider: .chatgpt,
        externalConversationID: "c-1",
        originalURL: URL(string: "https://chatgpt.com/c/c-1")
    )
    let conversation = Conversation(
        id: conversationID,
        provider: .chatgpt,
        externalID: "c-1",
        title: "Happy",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2),
        sourceLocator: locator,
        importMethod: .exportArchive,
        rawContentHash: ContentHasher.hash("c-1")
    )
    let user = Message(
        conversationID: conversationID,
        externalID: "u1",
        role: .user,
        contentMarkdown: "Hello",
        createdAt: Date(timeIntervalSince1970: 1),
        sequenceNumber: 0,
        contentHash: ContentHasher.hashMessage(role: .user, text: "Hello", externalID: "u1"),
        rawJSON: Data(#"{"id":"u1"}"#.utf8)
    )
    let assistant = Message(
        conversationID: conversationID,
        externalID: "a1",
        parentMessageID: user.id,
        role: .assistant,
        contentMarkdown: "```swift\nprint(1)\n```",
        createdAt: Date(timeIntervalSince1970: 2),
        sequenceNumber: 1,
        contentHash: ContentHasher.hashMessage(
            role: .assistant,
            text: "```swift\nprint(1)\n```",
            externalID: "a1"
        ),
        rawJSON: Data(#"{"id":"a1"}"#.utf8)
    )
    return [
        .progress(ImportProgress(discovered: 1)),
        .conversation(conversation),
        .message(user),
        .message(assistant),
        .checkpoint(
            ImportCheckpoint(adapterID: "Scripted", sourceKey: "default", cursor: "done")
        ),
    ]
}

private struct ScriptedImportAdapter: ConversationAdapter {
    let identifier = "Scripted"
    let displayName = "Scripted"
    let capabilities: AdapterCapabilities = [.bulkImport, .incrementalImport]
    let events: [NormalizedEvent]

    func discoverSources() async throws -> [DiscoveredSource] {
        [DiscoveredSource(sourceKey: "default", displayName: "default")]
    }

    func importChanges(since _: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        let events = self.events
        return AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }
}
