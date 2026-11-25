import AdapterCore
import Foundation
import GeminiCLIAdapter
import Testing
import ThreadVaultDomain

@Suite("GeminiCLIAdapterTests")
struct GeminiCLIAdapterTests {
    @Test("parses JSONL metadata, messages, thinking, tools, and quarantines bad lines")
    func parseJSONLSample() throws {
        let data = try Data(contentsOf: fixture("session-sample.jsonl"))
        let parsed = GeminiCLISessionParser.parseJSONL(
            data: data,
            sourceFile: "/tmp/.gemini/tmp/demo/chats/session-2026-07-21-a1b2c3d4.jsonl",
            adapterID: "GeminiCLI",
            workspacePath: "/tmp/demo-gemini-project"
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
        #expect(conversations[0].externalID == "a1b2c3d4-e5f6-7890-abcd-ef1234567890")
        #expect(conversations[0].provider == .geminiCLI)
        #expect(conversations[0].workspacePath == "/tmp/demo-gemini-project")
        #expect(conversations[0].title == "List project files")
        #expect(conversations[0].model == "gemini-2.5-pro")
        #expect(messages.count == 4) // user, thinking, assistant, assistant
        #expect(messages.contains { $0.role == .thinking })
        #expect(messages.contains { $0.contentMarkdown.contains("```swift") })
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "run_shell_command")
        #expect(tools[0].resultJSON != nil)
        #expect(tools[0].exitCode == 0)
        #expect(parsed.quarantined == 1)
        #expect(quarantines.count == 1)
    }

    @Test("parses legacy single-file ConversationRecord JSON")
    func parseLegacy() throws {
        let data = try Data(contentsOf: fixture("session-legacy-sample.json"))
        let parsed = GeminiCLISessionParser.parseLegacyJSON(
            data: data,
            sourceFile: "session-legacy-sample.json",
            adapterID: "GeminiCLI"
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
        #expect(conversations[0].externalID == "b2c3d4e5-f6a7-8901-bcde-f12345678901")
        #expect(conversations[0].title == "Legacy hello")
        #expect(messages.count == 2)
        #expect(parsed.quarantined == 0)
    }

    @Test("adapter discovers fixture sessions and streams events")
    func adapterStream() async throws {
        let dir = fixture("session-sample.jsonl").deletingLastPathComponent()
        let adapter = GeminiCLISource(searchRoots: [dir])
        #expect(adapter.capabilities.contains(.liveWatch))
        #expect(adapter.capabilities.contains(.toolCalls))
        #expect(adapter.capabilities.contains(.continueConversation))

        var toolCount = 0
        var conversationCount = 0
        for try await event in adapter.importChanges(since: nil) {
            if case .toolCall = event { toolCount += 1 }
            if case .conversation = event { conversationCount += 1 }
        }
        #expect(toolCount == 1)
        #expect(conversationCount == 2) // jsonl + legacy
    }

    @Test("continueConversation streams Gemini stream-json via fake-cli")
    func continueViaFakeCLI() async throws {
        let adapter = GeminiCLISource(cliExecutable: processFakeCLI())
        var text = ""
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(
                provider: .geminiCLI,
                sessionID: "a1b2c3d4-e5f6-7890-abcd-ef1234567890"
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
        #expect(text.contains("Gemini"))
        #expect(finished)
    }
}

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/GeminiCLI/\(name)")
}

private func processFakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
