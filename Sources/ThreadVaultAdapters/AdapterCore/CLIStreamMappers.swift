import Foundation
import ThreadVaultDomain

/// Codex `codex exec resume --json` NDJSON mapper (tolerant of item.* and EventMsg shapes).
public struct CodexJSONLStreamMapper: CLIStreamMapper {
    public init() {}

    public func mapJSON(_ data: Data) -> [LiveConversationEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let type = (object["type"] as? String)
            ?? (object["msg"] as? [String: Any])?["type"] as? String
            ?? ""

        switch type {
        case "agent_message_content_delta":
            if let delta = stringValue(object["delta"]) ?? stringValue(object["text"]) {
                return [.textDelta(delta)]
            }
        case "reasoning_content_delta", "agent_reasoning":
            if let delta = stringValue(object["delta"])
                ?? stringValue(object["text"])
                ?? stringValue((object["summary"] as? [String: Any])?["text"])
            {
                return [.thinkingDelta(delta)]
            }
        case "agent_message":
            if let text = stringValue(object["text"])
                ?? stringValue(object["message"])
                ?? partText(object["content"])
            {
                return [
                    .textDelta(text),
                    .messageCompleted(role: .assistant, contentMarkdown: text, rawJSON: data),
                ]
            }
        case "item.completed", "item_completed":
            if let item = object["item"] as? [String: Any] {
                return mapItem(item, raw: data)
            }
        case "exec_command_begin", "item.started":
            if let item = object["item"] as? [String: Any],
               (item["type"] as? String) == "command_execution"
            {
                let name = (item["command"] as? String) ?? "command"
                let args = (try? JSONSerialization.data(withJSONObject: item)) ?? Data()
                return [.toolCallStarted(name: name, argumentsJSON: args)]
            }
            if let command = object["command"] as? String {
                let args = jsonObject(["command": command])
                return [.toolCallStarted(name: command, argumentsJSON: args)]
            }
        case "exec_command_end":
            let name = (object["command"] as? String) ?? "command"
            let exit = intValue(object["exit_code"])
            let result = jsonObject([
                "stdout": object["stdout"] as? String ?? "",
                "stderr": object["stderr"] as? String ?? "",
            ])
            return [.toolCallFinished(name: name, resultJSON: result, exitCode: exit)]
        case "turn.completed", "turn_complete", "task_complete":
            return []
        default:
            // Nested item on generic envelopes
            if let item = object["item"] as? [String: Any] {
                return mapItem(item, raw: data)
            }
        }
        return []
    }

    private func mapItem(_ item: [String: Any], raw: Data) -> [LiveConversationEvent] {
        let itemType = item["type"] as? String ?? ""
        switch itemType {
        case "agent_message":
            if let text = stringValue(item["text"]) ?? partText(item["content"]) {
                return [
                    .textDelta(text),
                    .messageCompleted(role: .assistant, contentMarkdown: text, rawJSON: raw),
                ]
            }
        case "reasoning":
            if let text = stringValue(item["text"]) ?? partText(item["summary"]) {
                return [.thinkingDelta(text)]
            }
        case "command_execution":
            let name = (item["command"] as? String) ?? "command"
            if item["exit_code"] != nil || item["aggregated_output"] != nil {
                let result = (try? JSONSerialization.data(withJSONObject: item)) ?? Data()
                return [
                    .toolCallFinished(
                        name: name,
                        resultJSON: result,
                        exitCode: intValue(item["exit_code"])
                    ),
                ]
            }
            let args = (try? JSONSerialization.data(withJSONObject: item)) ?? Data()
            return [.toolCallStarted(name: name, argumentsJSON: args)]
        default:
            break
        }
        return []
    }
}

/// Claude Code `--output-format stream-json` mapper.
public struct ClaudeStreamJSONMapper: CLIStreamMapper {
    public init() {}

    public func mapJSON(_ data: Data) -> [LiveConversationEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let type = object["type"] as? String ?? ""
        switch type {
        case "content_block_delta":
            if let delta = object["delta"] as? [String: Any] {
                let deltaType = delta["type"] as? String ?? ""
                if deltaType == "text_delta" || delta["text"] != nil,
                   let text = delta["text"] as? String
                {
                    return [.textDelta(text)]
                }
                if deltaType == "thinking_delta", let text = delta["thinking"] as? String {
                    return [.thinkingDelta(text)]
                }
            }
        case "content_block_start":
            if let block = object["content_block"] as? [String: Any],
               (block["type"] as? String) == "tool_use"
            {
                let name = (block["name"] as? String) ?? "tool"
                let args = jsonObject(block["input"] ?? [:])
                return [.toolCallStarted(name: name, argumentsJSON: args)]
            }
            if let block = object["content_block"] as? [String: Any],
               (block["type"] as? String) == "thinking",
               let thinking = block["thinking"] as? String
            {
                return [.thinkingDelta(thinking)]
            }
        case "assistant":
            if let message = object["message"] as? [String: Any],
               let text = partText(message["content"]), !text.isEmpty
            {
                return [
                    .textDelta(text),
                    .messageCompleted(role: .assistant, contentMarkdown: text, rawJSON: data),
                ]
            }
        case "result":
            return [.finished(reason: (object["subtype"] as? String) ?? "result")]
        case "user":
            // tool_result in user message
            if let message = object["message"] as? [String: Any],
               let parts = message["content"] as? [[String: Any]]
            {
                for part in parts where (part["type"] as? String) == "tool_result" {
                    let name = (part["tool_use_id"] as? String) ?? "tool"
                    let result = jsonObject(part["content"] ?? "")
                    let exit = (part["is_error"] as? Bool) == true ? 1 : 0
                    return [.toolCallFinished(name: name, resultJSON: result, exitCode: exit)]
                }
            }
        default:
            break
        }
        return []
    }
}

/// Gemini CLI `--output-format stream-json` mapper (`init`/`message`/`tool_use`/`tool_result`/`result`).
public struct GeminiStreamJSONMapper: CLIStreamMapper {
    public init() {}

    public func mapJSON(_ data: Data) -> [LiveConversationEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let type = object["type"] as? String ?? ""
        switch type {
        case "message":
            let role = (object["role"] as? String ?? "assistant").lowercased()
            if role == "user" { return [] }
            if let text = stringValue(object["content"])
                ?? stringValue(object["delta"])
                ?? stringValue(object["text"]),
               !text.isEmpty
            {
                if object["delta"] != nil || object["partial"] as? Bool == true {
                    return [.textDelta(text)]
                }
                return [
                    .textDelta(text),
                    .messageCompleted(role: .assistant, contentMarkdown: text, rawJSON: data),
                ]
            }
        case "tool_use":
            let name = (object["name"] as? String) ?? "tool"
            let args = jsonObject(object["args"] ?? object["arguments"] ?? [:])
            return [.toolCallStarted(name: name, argumentsJSON: args)]
        case "tool_result":
            let name = (object["name"] as? String) ?? "tool"
            let result = jsonObject(object["output"] ?? object["result"] ?? [:])
            return [.toolCallFinished(name: name, resultJSON: result, exitCode: 0)]
        case "error":
            if let message = stringValue(object["message"]) ?? stringValue(object["error"]) {
                return [.stderr(message)]
            }
        case "result":
            return [.finished(reason: (object["status"] as? String) ?? "result")]
        case "init":
            return []
        default:
            break
        }
        return []
    }
}

// MARK: - Shared helpers

private func stringValue(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    return nil
}

private func intValue(_ value: Any?) -> Int? {
    if let i = value as? Int { return i }
    if let i = value as? Int32 { return Int(i) }
    if let n = value as? NSNumber { return n.intValue }
    return nil
}

private func partText(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    guard let parts = value as? [Any] else { return nil }
    let texts = parts.compactMap { part -> String? in
        if let s = part as? String { return s }
        if let dict = part as? [String: Any] {
            return dict["text"] as? String
        }
        return nil
    }
    let joined = texts.joined(separator: "\n")
    return joined.isEmpty ? nil : joined
}

private func jsonObject(_ value: Any) -> Data {
    if let data = value as? Data { return data }
    if let s = value as? String { return Data(s.utf8) }
    if JSONSerialization.isValidJSONObject(value),
       let data = try? JSONSerialization.data(withJSONObject: value)
    {
        return data
    }
    return Data()
}
