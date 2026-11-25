import AdapterCore
import Foundation
import GeminiTakeoutAdapter
import Testing
import ThreadVaultDomain

@Suite("GeminiTakeoutTests")
struct GeminiTakeoutTests {
    @Test("groups same titleUrl into one conversation with turns")
    func groupsByAppURL() throws {
        let data = try Data(contentsOf: fixture("MyActivity.json"))
        let parsed = GeminiTakeoutParser.parseMyActivityJSON(
            data: data,
            sourceFile: "MyActivity.json",
            adapterID: "GeminiTakeout"
        )

        let conversations = parsed.events.compactMap { event -> Conversation? in
            if case .conversation(let c) = event { return c }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let m) = event { return m }
            return nil
        }

        #expect(conversations.count == 2) // abc123 group + singleton
        let grouped = try #require(conversations.first { $0.externalID == "abc123" })
        #expect(grouped.sourceLocator.originalURL?.host == "gemini.google.com")

        let groupedMessages = messages.filter { $0.conversationID == grouped.id }
        #expect(groupedMessages.count == 4) // 2 user + 2 assistant
        #expect(groupedMessages.contains { $0.contentMarkdown.contains("```sql") })
        #expect(groupedMessages.contains { $0.contentMarkdown == "And BM25?" })
        #expect(groupedMessages.allSatisfy { $0.rawJSON != nil })
    }

    @Test("HTML path quarantines with JSON re-export hint")
    func htmlHint() throws {
        let data = try Data(contentsOf: fixture("MyActivity.html"))
        let events = GeminiTakeoutParser.parseMyActivityHTML(
            data: data,
            sourceFile: "MyActivity.html",
            adapterID: "GeminiTakeout"
        )
        let quarantines = events.compactMap { event -> QuarantineEvent? in
            if case .quarantine(let q) = event { return q }
            return nil
        }
        #expect(quarantines.count == 1)
        #expect(quarantines[0].errorDescription.contains("JSON"))
        #expect(String(data: quarantines[0].rawBytes, encoding: .utf8)?.contains("Takeout") == true)
    }

    @Test("corrupt JSON quarantines")
    func corruptJSON() throws {
        let data = try Data(contentsOf: fixture("corrupt.json"))
        let parsed = GeminiTakeoutParser.parseMyActivityJSON(
            data: data,
            sourceFile: "corrupt.json",
            adapterID: "GeminiTakeout"
        )
        #expect(parsed.quarantined == 1)
    }

    @Test("adapter streams JSON fixture and hides continue")
    func adapterStream() async throws {
        let adapter = GeminiTakeoutSource(searchRoots: [fixture("MyActivity.json")])
        #expect(adapter.capabilities.contains(.bulkImport))
        #expect(!adapter.capabilities.contains(.continueConversation))

        var messageCount = 0
        for try await event in adapter.importChanges(since: nil) {
            if case .message = event { messageCount += 1 }
        }
        #expect(messageCount >= 4)
    }
}

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/GeminiTakeout/\(name)")
}
