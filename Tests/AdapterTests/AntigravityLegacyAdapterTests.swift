import AdapterCore
import AntigravityLegacyAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("AntigravityLegacyAdapterTests")
struct AntigravityLegacyAdapterTests {
    @Test("parses transcript USER_INPUT, PLANNER_RESPONSE, and tools")
    func parseSample() throws {
        let data = try Data(contentsOf: fixtureTranscript())
        let parsed = AntigravityTranscriptParser.parseJSONL(
            data: data,
            sourceFile: fixtureTranscript().path,
            adapterID: "AntigravityLegacy"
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
        #expect(conversations[0].externalID == "aa11bb22-cc33-4455-6677-889900aabbcc")
        #expect(conversations[0].title.contains("get-docker"))
        #expect(messages.filter { $0.role == .user }.count == 2)
        #expect(messages.filter { $0.role == .assistant }.count == 2)
        #expect(messages.filter { $0.role == .tool }.count == 1)
        #expect(messages.contains { $0.contentMarkdown.contains("Docker convenience") })
        #expect(messages.contains { $0.contentMarkdown == "What is get-docker.sh?" })
        #expect(tools.contains { $0.toolName == "view_file" })
        #expect(quarantines.count == 1)
        #expect(parsed.quarantined == 1)
    }

    @Test("extractUserRequest strips metadata wrappers")
    func extractRequest() {
        let raw = "<USER_REQUEST>\nHello\n</USER_REQUEST>\n<meta>x</meta>"
        #expect(AntigravityTranscriptParser.extractUserRequest(raw) == "Hello")
    }

    @Test("adapter discovers fixture transcript and streams events")
    func discoverAndImport() async throws {
        let root = fixtureRoot()
        let adapter = AntigravityLegacySource(searchRoots: [root])
        #expect(adapter.capabilities.contains(.bulkImport))
        #expect(!adapter.capabilities.contains(.continueConversation))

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
        #expect(messageCount >= 4)
    }
}

private func fixtureTranscript() -> URL {
    fixtureRoot()
        .appendingPathComponent("brain")
        .appendingPathComponent("aa11bb22-cc33-4455-6677-889900aabbcc")
        .appendingPathComponent(".system_generated/logs/transcript.jsonl")
}

private func fixtureRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/Antigravity")
}
