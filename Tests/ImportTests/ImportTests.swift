import AdapterCore
import ClaudeCodeAdapter
import Foundation
import GRDB
import Synchronization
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

    @Test("tool call attaches to a message stored under an older id scheme")
    func toolCallFollowsDedupedMessageID() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let legacyMessageID = MessageID()
        let currentMessageID = MessageID()
        let coordinator = ImportCoordinator(database: db)

        // First run: message persisted under the legacy id, no tool calls.
        _ = try await coordinator.importEvents(
            from: ScriptedImportAdapter(events: [
                .conversation(dedupConversation(conversationID)),
                .message(dedupMessage(id: legacyMessageID, conversationID: conversationID)),
            ]).importChanges(since: nil),
            adapterID: "Scripted"
        )

        // Second run: same external ids, new domain id, plus a tool call on it.
        _ = try await coordinator.importEvents(
            from: ScriptedImportAdapter(events: [
                .conversation(dedupConversation(conversationID)),
                .message(dedupMessage(id: currentMessageID, conversationID: conversationID)),
                .toolCall(
                    ToolCall(
                        messageID: currentMessageID,
                        toolName: "Bash",
                        argumentsJSON: Data(#"{"command":"ls"}"#.utf8),
                        exitCode: 0
                    )
                ),
            ]).importChanges(since: nil),
            adapterID: "Scripted"
        )

        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == 1)
        let toolMessageID = try await db.dbPool.read {
            try String.fetchOne($0, sql: "SELECT message_id FROM tool_call")
        }
        #expect(toolMessageID == legacyMessageID.rawValue.uuidString)
    }

    @Test("tool call without a stored message is quarantined, not a FK failure")
    func orphanToolCallQuarantined() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let progress = try await ImportCoordinator(database: db).importEvents(
            from: ScriptedImportAdapter(events: [
                .conversation(dedupConversation(conversationID)),
                .toolCall(
                    ToolCall(
                        messageID: MessageID(),
                        toolName: "Bash",
                        argumentsJSON: Data(#"{"command":"ls"}"#.utf8)
                    )
                ),
            ]).importChanges(since: nil),
            adapterID: "Scripted"
        )

        #expect(progress.quarantined == 1)
        #expect(try await db.dbPool.read { try ToolCallRecord.fetchCount($0) } == 0)
        #expect(try await db.dbPool.read { try ImportQuarantineRecord.fetchCount($0) } == 1)
    }

    @Test("orphan quarantine keeps the dropped record and is not duplicated on replay")
    func orphanQuarantineKeepsPayload() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let orphan = ToolCall(
            messageID: MessageID(),
            toolName: "Bash",
            argumentsJSON: Data(#"{"command":"orphan-marker"}"#.utf8)
        )
        let coordinator = ImportCoordinator(database: db)
        for _ in 0..<2 {
            _ = try await coordinator.importEvents(
                from: ScriptedImportAdapter(events: [
                    .conversation(dedupConversation(conversationID)),
                    .toolCall(orphan),
                ]).importChanges(since: nil),
                adapterID: "Scripted"
            )
        }

        let records = try await db.dbPool.read { try ImportQuarantineRecord.fetchAll($0) }
        #expect(records.count == 1)
        let record = try #require(records.first).opened(using: db.crypto)
        #expect(record.adapterID == "Scripted")
        let payload = String(decoding: record.rawBytes, as: UTF8.self)
        #expect(payload.contains("toolCall"))
        #expect(payload.contains("Bash"))
        #expect(payload.contains(orphan.id.rawValue.uuidString))
    }

    @Test("appended message whose parent was stored under an older id imports without FK failure")
    func appendedMessageParentFollowsDedupedID() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let legacyMessageID = MessageID()
        let currentMessageID = MessageID()
        let coordinator = ImportCoordinator(database: db)

        _ = try await coordinator.importEvents(
            from: ScriptedImportAdapter(events: [
                .conversation(dedupConversation(conversationID)),
                .message(dedupMessage(id: legacyMessageID, conversationID: conversationID)),
            ]).importChanges(since: nil),
            adapterID: "Scripted"
        )

        let reply = Message(
            conversationID: conversationID,
            externalID: "user-2",
            parentMessageID: currentMessageID,
            role: .user,
            contentMarkdown: "next",
            createdAt: Date(timeIntervalSince1970: 3),
            sequenceNumber: 1,
            contentHash: ContentHasher.hashMessage(role: .user, text: "next", externalID: "user-2"),
            rawJSON: Data(#"{}"#.utf8)
        )
        _ = try await coordinator.importEvents(
            from: ScriptedImportAdapter(events: [
                .conversation(dedupConversation(conversationID)),
                .message(dedupMessage(id: currentMessageID, conversationID: conversationID)),
                .message(reply),
            ]).importChanges(since: nil),
            adapterID: "Scripted"
        )

        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == 2)
        let parent = try await db.dbPool.read {
            try String.fetchOne($0, sql: "SELECT parent_message_id FROM message WHERE parent_message_id IS NOT NULL")
        }
        #expect(parent == legacyMessageID.rawValue.uuidString)
    }

    @Test("tool call re-imported under a new message id updates the existing row")
    func toolCallReconcilesAcrossMessageIDs() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let legacyMessageID = MessageID()
        let currentMessageID = MessageID()
        let coordinator = ImportCoordinator(database: db)
        func toolCall(on messageID: MessageID, exitCode: Int) -> ToolCall {
            ToolCall(
                messageID: messageID,
                toolName: "Bash",
                argumentsJSON: Data(#"{"command":"ls"}"#.utf8),
                exitCode: exitCode
            )
        }

        for (messageID, exitCode) in [(legacyMessageID, 1), (currentMessageID, 0)] {
            _ = try await coordinator.importEvents(
                from: ScriptedImportAdapter(events: [
                    .conversation(dedupConversation(conversationID)),
                    .message(dedupMessage(id: messageID, conversationID: conversationID)),
                    .toolCall(toolCall(on: messageID, exitCode: exitCode)),
                ]).importChanges(since: nil),
                adapterID: "Scripted"
            )
        }

        #expect(try await db.dbPool.read { try ToolCallRecord.fetchCount($0) } == 1)
        let exit = try await db.dbPool.read { try Int.fetchOne($0, sql: "SELECT exit_code FROM tool_call") }
        #expect(exit == 0)
    }

    @Test("re-import keeps the newer title and updatedAt of a conversation at equal richness")
    func conversationMetadataMerges() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        var renamed = dedupConversation(conversationID)
        renamed.title = "Renamed"
        renamed.updatedAt = Date(timeIntervalSince1970: 100)
        var stale = dedupConversation(conversationID)
        stale.title = "Stale"
        let coordinator = ImportCoordinator(database: db)

        for conversation in [dedupConversation(conversationID), renamed, stale] {
            _ = try await coordinator.importEvents(
                from: ScriptedImportAdapter(events: [.conversation(conversation)]).importChanges(since: nil),
                adapterID: "Scripted"
            )
        }

        let stored = try await db.dbPool.read { try ConversationStore.fetchAll(db: $0, crypto: db.crypto) }
        #expect(stored.count == 1)
        #expect(stored.first?.title == "Renamed")
        #expect(stored.first?.updatedAt == Date(timeIntervalSince1970: 100))
    }

    @Test("run streams an adapter once, not once per discovered source")
    func runCallsImportChangesOnce() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let adapter = CountingMultiSourceAdapter(sourceCount: 5)
        let coordinator = ImportCoordinator(database: db)

        _ = try await coordinator.run(adapter: adapter)
        #expect(adapter.importCalls.withLock { $0 } == 1)

        _ = try await coordinator.run(adapter: adapter)
        #expect(adapter.importCalls.withLock { $0 } == 2)
    }

    @Test("run re-imports only new or changed Claude Code session files")
    func runImportsOnlyChangedSources() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tv-incremental-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for file in try fm.contentsOfDirectory(at: claudeCodeResumeFixtures(), includingPropertiesForKeys: nil) {
            try fm.copyItem(at: file, to: root.appendingPathComponent(file.lastPathComponent))
        }

        let source = ClaudeCodeSource(searchRoots: [root])
        let coordinator = ImportCoordinator(database: db)
        func checkpointCount() async throws -> Int {
            try await db.dbPool.read { try ImportCheckpointRecord.fetchCount($0) }
        }

        // First run imports both files and checkpoints each of them.
        let first = try await coordinator.run(adapter: source)
        #expect(first.parsed > 0)
        #expect(try await checkpointCount() == 2)
        // The adapter's cursor is kept; the file fingerprint lives in its own column.
        let checkpoints = try await db.dbPool.read { try ImportCheckpointRecord.fetchAll($0) }
        #expect(checkpoints.allSatisfy { $0.sourceFingerprint?.hasPrefix("v1:") == true })
        #expect(checkpoints.allSatisfy { $0.cursor?.hasPrefix("v1:") != true })

        // Nothing changed: nothing is parsed.
        #expect(try await coordinator.run(adapter: source).parsed == 0)

        // A new file that sorts before the existing ones is still picked up.
        try fm.copyItem(
            at: claudeCodeSampleFixtures().appendingPathComponent("session-sample.jsonl"),
            to: root.appendingPathComponent("00000000-0000-4000-8000-000000000000.jsonl")
        )
        #expect(try await coordinator.run(adapter: source).parsed > 0)
        #expect(try await checkpointCount() == 3)
        #expect(try await db.dbPool.read { try ConversationRecord.fetchCount($0) } == 3)

        // A changed file (here: the first one in sort order) is parsed again; dedup keeps rows stable.
        let messagesBefore = try await db.dbPool.read { try MessageRecord.fetchCount($0) }
        try fm.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: root.appendingPathComponent("00000000-0000-4000-8000-000000000000.jsonl").path
        )
        #expect(try await coordinator.run(adapter: source).parsed > 0)
        #expect(try await db.dbPool.read { try MessageRecord.fetchCount($0) } == messagesBefore)
        #expect(try await coordinator.run(adapter: source).parsed == 0)
    }

    @Test("SourceEventPump loads a source only when the consumer reaches it")
    func pumpLoadsLazily() async throws {
        let loaded = Mutex(0)
        let sources = (0..<3).map { DiscoveredSource(sourceKey: "s\($0)", displayName: "s\($0)") }
        let pump = SourceEventPump(
            discover: { sources },
            load: { source in
                loaded.withLock { $0 += 1 }
                return [
                    .checkpoint(ImportCheckpoint(adapterID: "Pump", sourceKey: source.sourceKey, cursor: source.sourceKey)),
                    .checkpoint(ImportCheckpoint(adapterID: "Pump", sourceKey: source.sourceKey, cursor: source.sourceKey)),
                ]
            }
        )

        _ = try await pump.next()
        #expect(loaded.withLock { $0 } == 1)
        _ = try await pump.next()
        #expect(loaded.withLock { $0 } == 1)

        var remaining = 0
        for try await _ in pump.stream() { remaining += 1 }
        #expect(remaining == 4)
        #expect(loaded.withLock { $0 } == 3)
    }
}

private final class CountingMultiSourceAdapter: ConversationAdapter {
    let identifier = "Counting"
    let displayName = "Counting"
    let capabilities: AdapterCapabilities = [.bulkImport, .incrementalImport]
    let sourceCount: Int

    init(sourceCount: Int) { self.sourceCount = sourceCount }
    let importCalls = Mutex(0)

    func discoverSources() async throws -> [DiscoveredSource] {
        (0..<sourceCount).map { DiscoveredSource(sourceKey: "source-\($0)", displayName: "source-\($0)") }
    }

    func importChanges(since _: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        importCalls.withLock { $0 += 1 }
        let identifier = self.identifier
        let keys = (0..<sourceCount).map { "source-\($0)" }
        return AsyncThrowingStream { continuation in
            for key in keys {
                continuation.yield(
                    .checkpoint(ImportCheckpoint(adapterID: identifier, sourceKey: key, cursor: key))
                )
            }
            continuation.finish()
        }
    }
}

private func dedupConversation(_ id: ConversationID) -> Conversation {
    Conversation(
        id: id,
        provider: .claudeCode,
        externalID: "session-1",
        title: "Dedup",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1),
        sourceLocator: SourceLocator(provider: .claudeCode, sessionID: "session-1"),
        importMethod: .localSession,
        rawContentHash: ContentHasher.hash("session-1")
    )
}

private func dedupMessage(id: MessageID, conversationID: ConversationID) -> Message {
    Message(
        id: id,
        conversationID: conversationID,
        externalID: "assistant-1",
        role: .assistant,
        contentMarkdown: "running",
        createdAt: Date(timeIntervalSince1970: 2),
        sequenceNumber: 0,
        contentHash: ContentHasher.hashMessage(role: .assistant, text: "running", externalID: "assistant-1"),
        rawJSON: Data(#"{}"#.utf8)
    )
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
