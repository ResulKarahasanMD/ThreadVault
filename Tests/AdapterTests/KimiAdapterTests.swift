import AdapterCore
import Foundation
import KimiAdapter
import Testing
import ThreadVaultDomain

@Suite("KimiAdapterTests")
struct KimiAdapterTests {
    @Test("parses wire.jsonl messages, thinking, and toolCalls")
    func parseSample() throws {
        let data = try Data(contentsOf: fixtureWire())
        let parsed = KimiWireParser.parseJSONL(
            data: data,
            sourceFile: fixtureWire().path,
            adapterID: "Kimi"
        )

        let conversations = parsed.events.compactMap { event -> Conversation? in
            if case .conversation(let c) = event { return c }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let m) = event { return m }
            return nil
        }
        let tools = parsed.events.compactMap { event -> ToolCall? in
            if case .toolCall(let t) = event { return t }
            return nil
        }
        let quarantines = parsed.events.compactMap { event -> QuarantineEvent? in
            if case .quarantine(let q) = event { return q }
            return nil
        }

        #expect(conversations.count == 1)
        #expect(conversations[0].externalID == "session_aabbccdd-1111-2222-3333-444455556666")
        #expect(conversations[0].title == "ThreadVault demo")
        #expect(conversations[0].workspacePath == "/Users/example/tmp/kimi-demo")
        #expect(messages.filter { $0.role == .user }.count == 2)
        #expect(messages.filter { $0.role == .assistant }.count == 2)
        #expect(messages.filter { $0.role == .tool }.count == 1)
        #expect(messages.filter { $0.role == .thinking }.count == 1)
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "Bash")
        #expect(quarantines.count == 1)
        #expect(parsed.quarantined == 1)
        #expect(messages.contains { $0.contentMarkdown.contains("ThreadVault archives") })
        // turn.prompt must not duplicate the user message from append_message
        #expect(messages.filter { $0.contentMarkdown == "What is ThreadVault?" }.count == 1)
    }

    @Test("live-shaped bootstrap wire yields conversation with zero messages")
    func parseBootstrapEmpty() throws {
        let wire = fixtureExportRoot()
            .appendingPathComponent("bootstrap_empty/agents/main/wire.jsonl")
        let data = try Data(contentsOf: wire)
        let parsed = KimiWireParser.parseJSONL(
            data: data,
            sourceFile: wire.path,
            adapterID: "KimiExport",
            importMethod: .exportArchive
        )
        let conversations = parsed.events.compactMap { event -> Conversation? in
            if case .conversation(let c) = event { return c }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let m) = event { return m }
            return nil
        }
        #expect(conversations.count == 1)
        #expect(conversations[0].externalID == "session_07e9577a-fd91-42c6-8eba-cf15a5bd1a5d")
        #expect(conversations[0].importMethod == .exportArchive)
        #expect(conversations[0].title == "New Session")
        #expect(messages.isEmpty)
        #expect(parsed.quarantined == 0)
    }

    @Test("adapter discovers fixture wire and streams events")
    func discoverAndImport() async throws {
        let root = fixtureSessionsRoot()
        let adapter = KimiSource(searchRoots: [root])
        #expect(adapter.capabilities.contains(.bulkImport))
        #expect(adapter.capabilities.contains(.continueConversation))

        let sources = try await adapter.discoverSources()
        #expect(sources.count == 1)

        var conversationCount = 0
        var messageCount = 0
        for try await event in adapter.importChanges(since: nil) {
            switch event {
            case .conversation: conversationCount += 1
            case .message: messageCount += 1
            default: break
            }
        }
        #expect(conversationCount == 1)
        #expect(messageCount >= 5)
    }

    @Test("KimiExport imports unzipped folder and ZIP")
    func exportFolderAndZip() async throws {
        let folder = fixtureExportRoot()
            .appendingPathComponent("session_aabbccdd-1111-2222-3333-444455556666")
        let zip = fixtureExportRoot()
            .appendingPathComponent("session_aabbccdd-1111-2222-3333-444455556666.zip")

        let folderAdapter = KimiExportSource(searchRoots: [folder])
        let folderSources = try await folderAdapter.discoverSources()
        #expect(folderSources.count == 1)

        var folderMessages = 0
        var folderMethod: ImportMethod?
        for try await event in folderAdapter.importChanges(since: nil) {
            switch event {
            case .message: folderMessages += 1
            case .conversation(let c):
                folderMethod = c.importMethod
                #expect(c.externalID == "session_aabbccdd-1111-2222-3333-444455556666")
            default: break
            }
        }
        #expect(folderMethod == .exportArchive)
        #expect(folderMessages >= 5)

        let zipAdapter = KimiExportSource(searchRoots: [zip])
        let zipSources = try await zipAdapter.discoverSources()
        #expect(zipSources.count == 1)
        var zipMessages = 0
        for try await event in zipAdapter.importChanges(since: nil) {
            if case .message = event { zipMessages += 1 }
        }
        #expect(zipMessages >= 5)
    }

    @Test("continueConversation streams via ProcessSupervisor + fake-cli")
    func continueViaFakeCLI() async throws {
        let adapter = KimiSource(cliExecutable: processFakeCLI())
        var text = ""
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(
                provider: .kimi,
                externalConversationID: "session_aabbccdd-1111-2222-3333-444455556666",
                sessionID: "session_aabbccdd-1111-2222-3333-444455556666"
            ),
            prompt: OutgoingPrompt(text: "hi")
        ) {
            switch event {
            case .textDelta(let delta): text += delta
            case .finished: finished = true
            default: break
            }
        }
        #expect(text.contains("Hello"))
        #expect(finished)
    }
}

private func fixtureWire() -> URL {
    fixtureSessionsRoot()
        .appendingPathComponent("wd_test")
        .appendingPathComponent("session_aabbccdd-1111-2222-3333-444455556666")
        .appendingPathComponent("agents/main/wire.jsonl")
}

private func fixtureSessionsRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/Kimi/sessions")
}

private func fixtureExportRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/Kimi/export")
}

private func processFakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
