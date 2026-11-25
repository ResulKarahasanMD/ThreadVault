import AdapterCore
import Foundation
import Testing
import ThreadVaultDomain

@Suite("CLIContinueMapperTests")
struct CLIContinueMapperTests {
    @Test("Codex mapper maps deltas and tool calls")
    func codexMapper() {
        let mapper = CodexJSONLStreamMapper()
        let delta = mapper.mapJSON(Data(#"{"type":"agent_message_content_delta","delta":"Hi"}"#.utf8))
        #expect(delta == [.textDelta("Hi")])
        let tool = mapper.mapJSON(Data(#"{"type":"exec_command_begin","command":"ls"}"#.utf8))
        #expect(tool.count == 1)
        if case .toolCallStarted(let name, _) = tool[0] {
            #expect(name == "ls")
        } else {
            Issue.record("expected toolCallStarted")
        }
    }

    @Test("Claude mapper maps text deltas")
    func claudeMapper() {
        let mapper = ClaudeStreamJSONMapper()
        let events = mapper.mapJSON(
            Data(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Yo"}}"#.utf8)
        )
        #expect(events == [.textDelta("Yo")])
    }

    @Test("Gemini mapper maps message and result")
    func geminiMapper() {
        let mapper = GeminiStreamJSONMapper()
        let msg = mapper.mapJSON(
            Data(#"{"type":"message","role":"assistant","content":"Hey","delta":true}"#.utf8)
        )
        #expect(msg == [.textDelta("Hey")])
        let done = mapper.mapJSON(Data(#"{"type":"result","status":"success"}"#.utf8))
        #expect(done == [.finished(reason: "success")])
    }
}
