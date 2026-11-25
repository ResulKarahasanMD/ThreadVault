import AdapterCore
import CodexAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("CodexAdapterTests")
struct CodexAdapterTests {
    @Test("parses session meta, messages, thinking, and tool calls")
    func parseSample() throws {
        let data = try Data(contentsOf: fixture("rollout-sample.jsonl"))
        let parsed = CodexRolloutParser.parseJSONL(
            data: data,
            sourceFile: "rollout-2026-07-22T20-18-30-019f8ad6-0821-7460-bbe7-cf8a27119757.jsonl",
            adapterID: "Codex"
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
        #expect(conversations[0].externalID == "019f8ad6-0821-7460-bbe7-cf8a27119757")
        #expect(conversations[0].workspacePath == "/tmp/demo-project")
        #expect(conversations[0].branchName == "main")
        #expect(messages.count == 3) // user, thinking, assistant
        #expect(messages.contains { $0.role == .thinking })
        #expect(messages.contains { $0.contentMarkdown.contains("```swift") })
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "exec")
        #expect(tools[0].resultJSON != nil)
        #expect(parsed.quarantined == 1)
        #expect(quarantines.count == 1)
    }

    @Test("adapter discovers fixture rollout and streams events")
    func adapterStream() async throws {
        let dir = fixture("rollout-sample.jsonl").deletingLastPathComponent()
        let adapter = CodexSource(searchRoots: [dir])
        #expect(adapter.capabilities.contains(.liveWatch))
        #expect(adapter.capabilities.contains(.continueConversation))

        var toolCount = 0
        for try await event in adapter.importChanges(since: nil) {
            if case .toolCall = event { toolCount += 1 }
        }
        #expect(toolCount == 1)
    }

    @Test("continueConversation streams via ProcessSupervisor + fake-cli")
    func continueViaFakeCLI() async throws {
        let adapter = CodexSource(cliExecutable: processFakeCLI())
        #expect(adapter.capabilities.contains(.continueConversation))

        var text = ""
        var toolStarted = 0
        var toolFinished = 0
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(
                provider: .codex,
                externalConversationID: "019f8ad6-0821-7460-bbe7-cf8a27119757",
                sessionID: "019f8ad6-0821-7460-bbe7-cf8a27119757"
            ),
            prompt: OutgoingPrompt(text: "hi")
        ) {
            switch event {
            case .textDelta(let delta): text += delta
            case .toolCallStarted: toolStarted += 1
            case .toolCallFinished: toolFinished += 1
            case .finished: finished = true
            default: break
            }
        }
        #expect(text.contains("Hello"))
        #expect(text.contains("Codex"))
        #expect(toolStarted == 1)
        #expect(toolFinished == 1)
        #expect(finished)
    }
}

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/Codex/\(name)")
}

private func processFakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
