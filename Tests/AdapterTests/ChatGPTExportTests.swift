import AdapterCore
import ChatGPTExportAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("ChatGPTExportTests")
struct ChatGPTExportTests {
    @Test("tree walk preserves both branches with shared parent")
    func branchingPreserved() throws {
        let data = try Data(contentsOf: fixture("branching.json"))
        let parsed = ChatGPTExportParser.parseConversationsJSON(
            data: data,
            sourceFile: "branching.json",
            adapterID: "ChatGPTExport"
        )

        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let message) = event { return message }
            return nil
        }
        let conversations = parsed.events.compactMap { event -> Conversation? in
            if case .conversation(let conversation) = event { return conversation }
            return nil
        }

        #expect(conversations.count == 1)
        #expect(conversations[0].externalID == "conv-branch-1")
        #expect(messages.count == 3)

        let user = try #require(messages.first { $0.externalID == "msg-user" })
        let a = try #require(messages.first { $0.externalID == "msg-a" })
        let b = try #require(messages.first { $0.externalID == "msg-b" })

        #expect(user.parentMessageID == nil)
        #expect(a.parentMessageID == user.id)
        #expect(b.parentMessageID == user.id)
        #expect(a.id != b.id)
        #expect(b.contentMarkdown.contains("```swift"))
        #expect(a.rawJSON != nil)
        #expect(b.rawJSON != nil)
    }

    @Test("content variants map thoughts and keep code fences")
    func contentVariants() throws {
        let data = try Data(contentsOf: fixture("content_variants.json"))
        let parsed = ChatGPTExportParser.parseConversationsJSON(
            data: data,
            sourceFile: "content_variants.json",
            adapterID: "ChatGPTExport"
        )
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let message) = event { return message }
            return nil
        }
        #expect(messages.contains { $0.role == .thinking })
        #expect(messages.contains { $0.contentMarkdown.contains("```python") })
        #expect(messages.contains { $0.contentMarkdown.contains("chatgpt-asset:file-abc") })
    }

    @Test("corrupt conversation quarantines; good conversation imports")
    func corruptQuarantine() throws {
        let data = try Data(contentsOf: fixture("corrupt_mixed.json"))
        let parsed = ChatGPTExportParser.parseConversationsJSON(
            data: data,
            sourceFile: "corrupt_mixed.json",
            adapterID: "ChatGPTExport"
        )
        let quarantines = parsed.events.compactMap { event -> QuarantineEvent? in
            if case .quarantine(let q) = event { return q }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let message) = event { return message }
            return nil
        }
        #expect(parsed.quarantined == 1)
        #expect(quarantines.count == 1)
        #expect(messages.count == 1)
        #expect(messages[0].contentMarkdown == "ok")
    }

    @Test("adapter discovers fixture and streams events")
    func adapterStream() async throws {
        let file = fixture("branching.json")
        let adapter = ChatGPTExportSource(searchRoots: [file])
        let sources = try await adapter.discoverSources()
        #expect(sources.contains { $0.path?.lastPathComponent == "branching.json" })

        var messageCount = 0
        #expect(adapter.capabilities.contains(.openOriginal))
        #expect(!adapter.capabilities.contains(.continueConversation))

        for try await event in adapter.importChanges(since: nil) {
            if case .message = event { messageCount += 1 }
        }
        #expect(messageCount >= 3)
    }

    @Test("openOriginal builds chatgpt.com URL locator")
    func openOriginalURL() async throws {
        let adapter = ChatGPTExportSource()
        // Don't actually open a browser in CI — verify require + invalid locator only.
        await #expect(throws: AdapterError.self) {
            try await adapter.openOriginal(locator: SourceLocator(provider: .chatgpt))
        }
    }
}

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // AdapterTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // repo root
        .appendingPathComponent("Fixtures/Synthetic/ChatGPT/\(name)")
}
