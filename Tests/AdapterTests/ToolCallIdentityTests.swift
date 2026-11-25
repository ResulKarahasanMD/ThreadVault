import AdapterCore
import AntigravityLegacyAdapter
import ClaudeCodeAdapter
import CodexAdapter
import CursorLegacyAdapter
import Foundation
import GeminiCLIAdapter
import KimiAdapter
import Testing
import ThreadVaultDomain

/// Tool call rows are deduped by primary key only, so a parser must give the same call
/// the same ID on every parse or each re-import stores another copy.
@Suite("ToolCallIdentityTests")
struct ToolCallIdentityTests {
    @Test("re-parsing a transcript yields the same tool call IDs", arguments: ToolCallTranscript.allCases)
    func toolCallIDsAreStable(_ transcript: ToolCallTranscript) throws {
        let first = try transcript.toolCalls()
        let second = try transcript.toolCalls()
        #expect(!first.isEmpty)
        #expect(first.map(\.id) == second.map(\.id))
    }

    /// Tool calls point at their message by ID and the importer does not remap message
    /// IDs after dedup, so message IDs must be stable too or re-imported calls dangle.
    @Test("re-parsing a transcript yields the same message IDs", arguments: ToolCallTranscript.allCases)
    func messageIDsAreStable(_ transcript: ToolCallTranscript) throws {
        let first = try transcript.messages()
        #expect(!first.isEmpty)
        #expect(first.map(\.id) == (try transcript.messages()).map(\.id))
    }
}

enum ToolCallTranscript: String, CaseIterable, Sendable {
    case claudeCode, codex, geminiCLI, cursor, kimi, antigravity

    func toolCalls() throws -> [ToolCall] {
        try events().compactMap { event -> ToolCall? in
            if case .toolCall(let call) = event { return call }
            return nil
        }
    }

    func messages() throws -> [Message] {
        try events().compactMap { event -> Message? in
            if case .message(let message) = event { return message }
            return nil
        }
    }

    private func events() throws -> [NormalizedEvent] {
        let parsed: [NormalizedEvent]
        switch self {
        case .claudeCode:
            parsed = ClaudeCodeSessionParser.parseJSONL(
                data: try Data(contentsOf: fixture("ClaudeCode/session-sample.jsonl")),
                sourceFile: "/tmp/projects/-tmp-demo/6a23c7b9-3fe7-49e1-9586-c1f5369bb264.jsonl",
                adapterID: "ClaudeCode"
            ).events
        case .codex:
            parsed = CodexRolloutParser.parseJSONL(
                data: try Data(contentsOf: fixture("Codex/rollout-sample.jsonl")),
                sourceFile: "rollout-2026-07-22T20-18-30-019f8ad6-0821-7460-bbe7-cf8a27119757.jsonl",
                adapterID: "Codex"
            ).events
        case .geminiCLI:
            parsed = GeminiCLISessionParser.parseJSONL(
                data: try Data(contentsOf: fixture("GeminiCLI/session-sample.jsonl")),
                sourceFile: "/tmp/.gemini/tmp/demo/chats/session-2026-07-21-a1b2c3d4.jsonl",
                adapterID: "GeminiCLI"
            ).events
        case .cursor:
            parsed = CursorAgentTranscriptParser.parseJSONL(
                data: try Data(contentsOf: fixture("Cursor/agent-transcript-sample.jsonl")),
                sourceFile: "/Users/example/.cursor/projects/Users-example-tmp-demo/agent-transcripts/abc-123/abc-123.jsonl",
                adapterID: "CursorLegacy"
            ).events
        case .kimi:
            let wire = fixture("Kimi/sessions/wd_test/session_aabbccdd-1111-2222-3333-444455556666/agents/main/wire.jsonl")
            parsed = KimiWireParser.parseJSONL(
                data: try Data(contentsOf: wire),
                sourceFile: wire.path,
                adapterID: "Kimi"
            ).events
        case .antigravity:
            let transcript = fixture(
                "Antigravity/brain/aa11bb22-cc33-4455-6677-889900aabbcc/.system_generated/logs/transcript.jsonl"
            )
            parsed = AntigravityTranscriptParser.parseJSONL(
                data: try Data(contentsOf: transcript),
                sourceFile: transcript.path,
                adapterID: "AntigravityLegacy"
            ).events
        }
        return parsed
    }

    private func fixture(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Synthetic/\(relativePath)")
    }
}
