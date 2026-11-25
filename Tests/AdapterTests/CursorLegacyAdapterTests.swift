import AdapterCore
import CursorLegacyAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("CursorLegacyAdapterTests")
struct CursorLegacyAdapterTests {
    @Test("parses agent transcript messages and tool_use")
    func parseSample() throws {
        let data = try Data(contentsOf: fixture("agent-transcript-sample.jsonl"))
        let parsed = CursorAgentTranscriptParser.parseJSONL(
            data: data,
            sourceFile: "/Users/example/.cursor/projects/Users-example-tmp-demo/agent-transcripts/abc-123/abc-123.jsonl",
            adapterID: "CursorLegacy"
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
        #expect(conversations[0].externalID == "abc-123")
        #expect(conversations[0].workspacePath == "/Users/example/tmp/demo")
        #expect(messages.count == 5)
        #expect(messages.filter { $0.role == .user }.count == 2)
        #expect(messages.filter { $0.role == .assistant }.count == 3)
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "Shell")
        #expect(quarantines.count == 1)
        #expect(parsed.quarantined == 1)
        #expect(messages.contains { $0.contentMarkdown.contains("demo project") })
    }

    @Test("adapter discovers fixture transcript and streams events")
    func discoverAndImport() async throws {
        let root = fixtureDir()
        let adapter = CursorLegacySource(searchRoots: [root])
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
        #expect(messageCount == 5)
    }

    @Test("continueConversation streams via ProcessSupervisor + fake-cli")
    func continueViaFakeCLI() async throws {
        let adapter = CursorLegacySource(cliExecutable: processFakeCLI())
        var text = ""
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(
                provider: .cursor,
                externalConversationID: "abc-123",
                sessionID: "abc-123"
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

private func fixture(_ name: String) -> URL {
    fixtureDir().appendingPathComponent(name)
}

private func fixtureDir() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/Cursor")
}

private func processFakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
