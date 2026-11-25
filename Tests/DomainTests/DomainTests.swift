import Foundation
import Testing
import ThreadVaultDomain

@Suite("DomainTests")
struct DomainTests {
    @Test("package version is set")
    func packageVersion() {
        #expect(!ThreadVaultDomain.packageVersion.isEmpty)
    }

    @Test("derived tool call IDs are stable and distinct per message and ordinal")
    func derivedToolCallIDs() {
        let first = MessageID()
        let second = MessageID()
        #expect(ToolCallID.derived(messageID: first, ordinal: 0) == ToolCallID.derived(messageID: first, ordinal: 0))
        #expect(ToolCallID.derived(messageID: first, ordinal: 0) != ToolCallID.derived(messageID: first, ordinal: 1))
        #expect(ToolCallID.derived(messageID: first, ordinal: 0) != ToolCallID.derived(messageID: second, ordinal: 0))
    }

    @Test("typed IDs round-trip and compare by raw UUID")
    func typedIDs() {
        let a = ConversationID()
        let b = ConversationID(a.rawValue)
        #expect(a == b)
        #expect(ConversationID() != a)
    }

    @Test("unknown role and provider are preserved")
    func unknownCasesPreserved() {
        let role = MessageRole(rawRole: "narrator")
        let provider = ProviderKind(rawProvider: "future-bot")
        #expect(role == .unknown("narrator"))
        #expect(provider == .unknown("future-bot"))
        #expect(role.description == "narrator")
    }

    @Test("content hash is stable for identical canonical inputs")
    func contentHashStability() {
        let h1 = ContentHasher.hashMessage(role: .user, text: "hello", externalID: "m1")
        let h2 = ContentHasher.hashMessage(role: .user, text: "hello", externalID: "m1")
        let h3 = ContentHasher.hashMessage(role: .user, text: "hello", externalID: "m2")
        #expect(h1 == h2)
        #expect(h1 != h3)
        #expect(h1.rawValue.count == 64)
    }

    @Test("message branch keeps parent links")
    func branchingParents() {
        let conversationID = ConversationID()
        let rootID = MessageID()
        let forkA = MessageID()
        let forkB = MessageID()

        let root = Message(
            id: rootID,
            conversationID: conversationID,
            externalID: "root",
            parentMessageID: nil,
            role: .user,
            contentMarkdown: "ask",
            createdAt: Date(timeIntervalSince1970: 1),
            sequenceNumber: 0,
            contentHash: ContentHasher.hashMessage(role: .user, text: "ask", externalID: "root"),
            rawJSON: Data(#"{"id":"root"}"#.utf8)
        )
        let editA = Message(
            id: forkA,
            conversationID: conversationID,
            externalID: "a",
            parentMessageID: rootID,
            role: .assistant,
            contentMarkdown: "answer A",
            createdAt: Date(timeIntervalSince1970: 2),
            sequenceNumber: 1,
            contentHash: ContentHasher.hashMessage(role: .assistant, text: "answer A", externalID: "a"),
            rawJSON: Data(#"{"id":"a"}"#.utf8)
        )
        let editB = Message(
            id: forkB,
            conversationID: conversationID,
            externalID: "b",
            parentMessageID: rootID,
            role: .assistant,
            contentMarkdown: "answer B",
            createdAt: Date(timeIntervalSince1970: 3),
            sequenceNumber: 1,
            contentHash: ContentHasher.hashMessage(role: .assistant, text: "answer B", externalID: "b"),
            rawJSON: Data(#"{"id":"b"}"#.utf8)
        )

        #expect(editA.parentMessageID == root.id)
        #expect(editB.parentMessageID == root.id)
        #expect(editA.id != editB.id)
        #expect(root.rawJSON != nil)
    }

    @Test("Codable round-trip for conversation + message")
    func codableRoundTrip() throws {
        let locator = SourceLocator(
            provider: .codex,
            externalConversationID: "sess-1",
            localFilePath: "/tmp/rollout.jsonl",
            sessionID: "sess-1"
        )
        let conversation = Conversation(
            provider: .codex,
            externalID: "sess-1",
            title: "Probe",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 200),
            model: "gpt-5",
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash("raw")
        )
        let message = Message(
            conversationID: conversation.id,
            externalID: "m1",
            role: .unknown("custom"),
            contentMarkdown: "```swift\nlet x = 1\n```",
            createdAt: Date(timeIntervalSince1970: 150),
            sequenceNumber: 0,
            contentHash: ContentHasher.hashMessage(
                role: .unknown("custom"),
                text: "```swift\nlet x = 1\n```",
                externalID: "m1"
            ),
            rawJSON: Data(#"{"k":1}"#.utf8)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970

        let cData = try encoder.encode(conversation)
        let mData = try encoder.encode(message)
        let c2 = try decoder.decode(Conversation.self, from: cData)
        let m2 = try decoder.decode(Message.self, from: mData)

        #expect(c2 == conversation)
        #expect(m2 == message)
        #expect(m2.contentMarkdown.contains("```swift"))
    }

    @Test("MarkdownExporter renders title, metadata, and ordered messages")
    func markdownExport() {
        let conversationID = ConversationID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let conversation = Conversation(
            id: conversationID,
            provider: .codex,
            externalID: "sess-export",
            title: "Export Me / Now",
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now,
            model: "gpt-5",
            workspacePath: "/Users/example/Developer/ThreadVault",
            sourceLocator: SourceLocator(provider: .codex, sessionID: "sess-export"),
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash("raw")
        )
        let messages = [
            Message(
                conversationID: conversationID,
                role: .assistant,
                contentMarkdown: "Second",
                createdAt: now.addingTimeInterval(-10),
                sequenceNumber: 1,
                contentHash: ContentHasher.hashMessage(role: .assistant, text: "Second", externalID: nil)
            ),
            Message(
                conversationID: conversationID,
                role: .user,
                contentMarkdown: "First",
                createdAt: now.addingTimeInterval(-20),
                sequenceNumber: 0,
                contentHash: ContentHasher.hashMessage(role: .user, text: "First", externalID: nil)
            ),
            Message(
                conversationID: conversationID,
                role: .thinking,
                contentMarkdown: "Hmm",
                createdAt: now.addingTimeInterval(-15),
                sequenceNumber: 0,
                contentHash: ContentHasher.hashMessage(role: .thinking, text: "Hmm", externalID: nil)
            ),
        ]

        let markdown = MarkdownExporter.render(
            conversation: conversation,
            messages: messages,
            now: now
        )
        #expect(markdown.contains("# Export Me / Now"))
        #expect(markdown.contains("Provider: codex"))
        #expect(markdown.contains("Workspace: /Users/example/Developer/ThreadVault"))
        #expect(markdown.contains("## User"))
        #expect(markdown.contains("First"))
        #expect(markdown.contains("## Assistant"))
        #expect(markdown.contains("Second"))
        // Ordered by sequence then time: user(0) before thinking(0, later) before assistant(1)
        let userIdx = markdown.range(of: "## User")!.lowerBound
        let thinkIdx = markdown.range(of: "## Thinking")!.lowerBound
        let assistantIdx = markdown.range(of: "## Assistant")!.lowerBound
        #expect(userIdx < thinkIdx)
        #expect(thinkIdx < assistantIdx)

        let filename = MarkdownExporter.suggestedFilename(for: conversation)
        #expect(filename.hasSuffix(".md"))
        #expect(filename.contains("export-me"))
        #expect(!filename.contains("/"))
    }

    @Test("UnifiedDiffParser classifies +/- and hunk lines")
    func unifiedDiffParser() {
        let diff = """
        --- a/a.swift
        +++ b/a.swift
        @@ -1,2 +1,3 @@
         keep
        -gone
        +added
        \\ No newline at end of file
        """
        let lines = UnifiedDiffParser.lines(in: diff)
        #expect(lines.map(\.kind) == [
            .header, .header, .hunk, .context, .deletion, .addition, .meta,
        ])
    }

    @Test("AuthOwner never encodes a credential field")
    func authOwnerShape() throws {
        let account = ProviderAccount(
            provider: .claudeCode,
            displayName: "Claude Code",
            authenticationOwner: .officialCLI(path: "/usr/local/bin/claude"),
            adapterIdentifier: "ClaudeCode"
        )
        let data = try JSONEncoder().encode(account)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.lowercased().contains("password"))
        #expect(!json.lowercased().contains("token"))
        #expect(json.contains("officialCLI") || json.contains("path"))
    }
}
