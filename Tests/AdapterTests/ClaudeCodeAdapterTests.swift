import AdapterCore
import ClaudeCodeAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("ClaudeCodeAdapterTests")
struct ClaudeCodeAdapterTests {
    @Test("parses titles, messages, thinking, tools, and quarantines bad lines")
    func parseSample() throws {
        let data = try Data(contentsOf: fixture("session-sample.jsonl"))
        let parsed = ClaudeCodeSessionParser.parseJSONL(
            data: data,
            sourceFile: "/tmp/projects/-tmp-demo/6a23c7b9-3fe7-49e1-9586-c1f5369bb264.jsonl",
            adapterID: "ClaudeCode"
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
        #expect(conversations[0].externalID == "6a23c7b9-3fe7-49e1-9586-c1f5369bb264")
        #expect(conversations[0].provider == .claudeCode)
        #expect(conversations[0].workspacePath == "/tmp/demo-claude-project")
        #expect(conversations[0].branchName == "main")
        #expect(conversations[0].title == "List project files")
        #expect(messages.count == 4) // user, thinking, assistant, assistant
        #expect(messages.contains { $0.role == .thinking })
        #expect(messages.contains { $0.contentMarkdown.contains("```swift") })
        #expect(messages[1].parentMessageID == messages[0].id)
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "Bash")
        #expect(tools[0].resultJSON != nil)
        #expect(tools[0].exitCode == 0)
        #expect(parsed.quarantined == 1)
        #expect(quarantines.count == 1)
    }

    @Test("adapter discovers fixture session and streams events")
    func adapterStream() async throws {
        let dir = fixture("session-sample.jsonl").deletingLastPathComponent()
        let adapter = ClaudeCodeSource(searchRoots: [dir])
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
        #expect(conversationCount == 1)
    }

    @Test("resumed session copies of earlier messages get their own stable message IDs")
    func resumedSessionMessageIDsArePerSession() throws {
        // `claude --resume` writes a new session file that starts with the earlier
        // session's lines, same `uuid`s included. Message IDs must not collide.
        let original = syntheticFixture("ClaudeCodeResume", "5a5a5a5a-0000-4000-8000-00000000000a.jsonl")
        let resumed = syntheticFixture("ClaudeCodeResume", "5b5b5b5b-0000-4000-8000-00000000000b.jsonl")
        let originalMessages = try parsedMessages(original)
        let resumedMessages = try parsedMessages(resumed)

        #expect(originalMessages.count == 2)
        #expect(resumedMessages.count == 4) // two copied + two new
        #expect(Set(originalMessages.map(\.id)).isDisjoint(with: resumedMessages.map(\.id)))
        #expect(resumedMessages[2].parentMessageID == resumedMessages[1].id)
        #expect(try parsedMessages(original).map(\.id) == originalMessages.map(\.id))
    }

    @Test("isMeta user lines injected by Claude Code are system messages, not the user's")
    func metaUserLinesAreSystemMessages() throws {
        let messages = try parsedMessages(
            syntheticFixture("ClaudeCodeMeta", "3c3c3c3c-0000-4000-8000-00000000000c.jsonl")
        )

        // caveat (meta), /remember (typed), skill prompt (meta), reply, "Thanks" (typed)
        #expect(messages.map(\.role) == [.system, .user, .system, .assistant, .user])
        #expect(messages[2].contentMarkdown == "Write the lasting project facts to memory.")
    }

    @Test("continueConversation streams Claude stream-json via fake-cli")
    func continueViaFakeCLI() async throws {
        let adapter = ClaudeCodeSource(cliExecutable: processFakeCLI())
        var text = ""
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(
                provider: .claudeCode,
                sessionID: "6a23c7b9-3fe7-49e1-9586-c1f5369bb264"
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
        #expect(text.contains("Claude"))
        #expect(finished)
    }
}

private func claudeCodeFixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/ClaudeCode/\(name)")
}

private func fixture(_ name: String) -> URL { claudeCodeFixture(name) }

/// Sibling of `Fixtures/Synthetic/ClaudeCode`, kept apart so `adapterStream` still sees one session.
private func syntheticFixture(_ directory: String, _ name: String) -> URL {
    claudeCodeFixture(name)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("\(directory)/\(name)")
}

private func parsedMessages(_ url: URL) throws -> [Message] {
    ClaudeCodeSessionParser.parseJSONL(
        data: try Data(contentsOf: url),
        sourceFile: url.path,
        adapterID: "ClaudeCode"
    ).events.compactMap { event -> Message? in
        if case .message(let m) = event { return m }
        return nil
    }
}

private func processFakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
