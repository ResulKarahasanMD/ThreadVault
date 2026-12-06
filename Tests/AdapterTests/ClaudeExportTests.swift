import AdapterCore
import ClaudeExportAdapter
import Foundation
import Testing
import ThreadVaultDomain

@Suite("ClaudeExportTests")
struct ClaudeExportTests {
    @Test("parses linear messages with thinking content and attachment")
    func basicParse() throws {
        let data = try Data(contentsOf: fixture("basic.json"))
        let parsed = ClaudeExportParser.parseExportJSON(
            data: data,
            sourceFile: "basic.json",
            adapterID: "ClaudeExport"
        )

        let conversations = parsed.events.compactMap { event -> Conversation? in
            if case .conversation(let c) = event { return c }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let m) = event { return m }
            return nil
        }
        var attachmentCount = 0
        var attachmentName: String?
        for event in parsed.events {
            if case .attachment(let attachment) = event {
                attachmentCount += 1
                attachmentName = attachment.filename
            }
        }

        #expect(conversations.count == 1)
        #expect(conversations[0].externalID == "11111111-1111-1111-1111-111111111111")
        #expect(conversations[0].sourceLocator.originalURL?.absoluteString.contains("claude.ai/chat/") == true)
        #expect(messages.count == 2)
        #expect(messages[0].role == .user)
        #expect(messages[1].parentMessageID == messages[0].id)
        #expect(messages[1].contentMarkdown.contains("FTS5"))
        #expect(messages[1].contentMarkdown.contains("```sql"))
        #expect(messages[1].contentMarkdown.contains("thinking"))
        #expect(messages[1].rawJSON != nil)
        #expect(attachmentCount == 1)
        #expect(attachmentName == "notes.txt")
    }

    @Test("attachment ids are stable across parses of the same export")
    func attachmentIDsStable() throws {
        let data = try Data(contentsOf: fixture("basic.json"))
        func attachmentIDs() -> [AttachmentID] {
            ClaudeExportParser.parseExportJSON(data: data, sourceFile: "basic.json", adapterID: "ClaudeExport")
                .events.compactMap { event -> AttachmentID? in
                    if case .attachment(let attachment) = event { return attachment.id }
                    return nil
                }
        }
        let first = attachmentIDs()
        #expect(first.count == 1)
        #expect(first == attachmentIDs())
    }

    @Test("corrupt conversation quarantines; good one imports")
    func corruptMixed() throws {
        let data = try Data(contentsOf: fixture("corrupt_mixed.json"))
        let parsed = ClaudeExportParser.parseExportJSON(
            data: data,
            sourceFile: "corrupt_mixed.json",
            adapterID: "ClaudeExport"
        )
        let quarantines = parsed.events.compactMap { event -> QuarantineEvent? in
            if case .quarantine(let q) = event { return q }
            return nil
        }
        let messages = parsed.events.compactMap { event -> Message? in
            if case .message(let m) = event { return m }
            return nil
        }
        #expect(parsed.quarantined == 1)
        #expect(quarantines.count == 1)
        #expect(messages.count == 1)
        #expect(messages[0].contentMarkdown == "ok")
    }

    @Test("adapter streams fixture events and hides continue")
    func adapterStream() async throws {
        let adapter = ClaudeExportSource(searchRoots: [fixture("basic.json")])
        #expect(adapter.capabilities.contains(.bulkImport))
        #expect(adapter.capabilities.contains(.openOriginal))
        #expect(!adapter.capabilities.contains(.continueConversation))

        var messageCount = 0
        for try await event in adapter.importChanges(since: nil) {
            if case .message = event { messageCount += 1 }
        }
        #expect(messageCount == 2)
    }
}

private func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Synthetic/ClaudeExport/\(name)")
}
