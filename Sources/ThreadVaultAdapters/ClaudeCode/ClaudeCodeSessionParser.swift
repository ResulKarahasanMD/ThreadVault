import AdapterCore
import Foundation
import ThreadVaultDomain

public enum ClaudeCodeSessionParser {
    public static func parseJSONL(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        var sessionID = sessionIDFromFilename(sourceFile) ?? UUID().uuidString
        var cwd: String?
        var branch: String?
        var model: String?
        var title: String?
        var createdAt = Date()
        var updatedAt = Date()
        var sawTimestamp = false

        struct PendingMessage {
            var role: MessageRole
            var text: String
            var externalID: String
            var parentExternalID: String?
            var createdAt: Date
            var rawJSON: Data
            var model: String?
        }
        struct PendingTool {
            var callID: String
            var name: String
            var arguments: Data
            var result: Data?
            var startedAt: Date?
            var finishedAt: Date?
            var exitCode: Int?
            var afterMessageExternalID: String?
        }

        var pendingMessages: [PendingMessage] = []
        var pendingTools: [PendingTool] = []
        var toolIndexByCallID: [String: Int] = [:]
        var sequence = 0

        for (lineNumber, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let lineData = Data(line.utf8)
            let object: [String: Any]
            do {
                guard let parsed = try JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    throw ClaudeCodeParseError.notObject
                }
                object = parsed
            } catch {
                events.append(
                    .quarantine(
                        QuarantineEvent(
                            adapterID: adapterID,
                            sourceFile: sourceFile,
                            sourceLineNumber: lineNumber + 1,
                            errorDescription: "invalid JSONL line",
                            rawBytes: lineData
                        )
                    )
                )
                quarantined += 1
                continue
            }

            if let id = (object["sessionId"] as? String) ?? (object["session_id"] as? String) {
                sessionID = id
            }
            if let path = object["cwd"] as? String, !path.isEmpty {
                cwd = path
            }
            if let gitBranch = (object["gitBranch"] as? String) ?? (object["git_branch"] as? String) {
                branch = gitBranch
            }
            if let ts = date(from: object["timestamp"]) {
                if !sawTimestamp {
                    createdAt = ts
                    sawTimestamp = true
                }
                updatedAt = ts
            }

            let type = object["type"] as? String ?? ""
            switch type {
            case "ai-title":
                if let t = object["aiTitle"] as? String, !t.isEmpty { title = t }
            case "custom-title":
                if let t = object["customTitle"] as? String, !t.isEmpty { title = t }

            case "user":
                let uuid = object["uuid"] as? String ?? "user-\(sequence)"
                let parentUUID = object["parentUuid"] as? String
                let message = object["message"] as? [String: Any] ?? [:]
                let content = message["content"]
                let toolResults = toolResultParts(content)
                if !toolResults.isEmpty {
                    for part in toolResults {
                        guard let callID = part.callID, let index = toolIndexByCallID[callID],
                              pendingTools.indices.contains(index)
                        else { continue }
                        pendingTools[index].result = part.resultData
                        pendingTools[index].finishedAt = date(from: object["timestamp"]) ?? updatedAt
                        pendingTools[index].exitCode = part.isError ? 1 : 0
                    }
                    if let enriched = object["toolUseResult"] {
                        if let first = toolResults.first?.callID,
                           let index = toolIndexByCallID[first],
                           pendingTools.indices.contains(index),
                           let data = jsonData(enriched)
                        {
                            pendingTools[index].result = data
                        }
                    }
                }
                if let body = userText(content), !body.isEmpty {
                    // isMeta lines are injected by Claude Code (skill/command prompts,
                    // caveats, reminders), not typed by the user.
                    let isMeta = object["isMeta"] as? Bool ?? false
                    pendingMessages.append(
                        PendingMessage(
                            role: isMeta ? .system : .user,
                            text: body,
                            externalID: uuid,
                            parentExternalID: parentUUID,
                            createdAt: date(from: object["timestamp"]) ?? updatedAt,
                            rawJSON: lineData,
                            model: nil
                        )
                    )
                    sequence += 1
                }

            case "assistant":
                let uuid = object["uuid"] as? String ?? "asst-\(sequence)"
                let parentUUID = object["parentUuid"] as? String
                let message = object["message"] as? [String: Any] ?? [:]
                if let m = message["model"] as? String { model = m }
                let content = message["content"]
                let ts = date(from: object["timestamp"]) ?? updatedAt

                if let thinking = thinkingText(content), !thinking.isEmpty {
                    pendingMessages.append(
                        PendingMessage(
                            role: .thinking,
                            text: thinking,
                            externalID: "\(uuid)-thinking",
                            parentExternalID: parentUUID,
                            createdAt: ts,
                            rawJSON: lineData,
                            model: nil
                        )
                    )
                    sequence += 1
                }

                let textBody = assistantText(content)
                let toolUses = toolUseParts(content)
                let messageExternalID: String
                if !textBody.isEmpty || !toolUses.isEmpty {
                    messageExternalID = uuid
                    pendingMessages.append(
                        PendingMessage(
                            role: .assistant,
                            text: textBody,
                            externalID: uuid,
                            parentExternalID: parentUUID,
                            createdAt: ts,
                            rawJSON: lineData,
                            model: model
                        )
                    )
                    sequence += 1
                } else {
                    messageExternalID = pendingMessages.last?.externalID ?? uuid
                }

                for tool in toolUses {
                    toolIndexByCallID[tool.callID] = pendingTools.count
                    pendingTools.append(
                        PendingTool(
                            callID: tool.callID,
                            name: tool.name,
                            arguments: tool.arguments,
                            startedAt: ts,
                            afterMessageExternalID: messageExternalID
                        )
                    )
                }

            default:
                break
            }
        }

        let resolvedTitle: String = {
            if let title, !title.isEmpty { return title }
            if let cwd, !cwd.isEmpty {
                return "Claude Code — \(URL(fileURLWithPath: cwd).lastPathComponent)"
            }
            return "Claude Code session"
        }()

        let conversationID = stableID(ConversationID.self, "claudeCode.session.\(sessionID)")
        let locator = SourceLocator(
            provider: .claudeCode,
            externalConversationID: sessionID,
            localFilePath: sourceFile,
            workspacePath: cwd,
            sessionID: sessionID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .claudeCode,
            externalID: sessionID,
            title: resolvedTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            model: model,
            workspacePath: cwd,
            repositoryURL: nil,
            branchName: branch,
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash(data)
        )

        var messages: [Message] = []
        var messageIDByExternal: [String: MessageID] = [:]
        for (index, pending) in pendingMessages.enumerated() {
            // Always hash: `claude --resume` copies earlier lines (same `uuid`) into the
            // new session's file, so the bare uuid is not unique across sessions.
            let messageID = hashedID(
                MessageID.self,
                "claudeCode.message.\(sessionID).\(pending.externalID)"
            )
            messageIDByExternal[pending.externalID] = messageID
            let parentID: MessageID? = {
                if let parentExternal = pending.parentExternalID {
                    // Prefer exact parent uuid; thinking suffix parents fall back to base uuid.
                    if let id = messageIDByExternal[parentExternal] { return id }
                    if let id = messageIDByExternal["\(parentExternal)-thinking"] { return id }
                }
                return nil
            }()
            messages.append(
                Message(
                    id: messageID,
                    conversationID: conversationID,
                    externalID: pending.externalID,
                    parentMessageID: parentID,
                    role: pending.role,
                    contentMarkdown: pending.text,
                    createdAt: pending.createdAt,
                    model: pending.model,
                    sequenceNumber: index,
                    contentHash: ContentHasher.hashMessage(
                        role: pending.role,
                        text: pending.text,
                        externalID: pending.externalID
                    ),
                    rawJSON: pending.rawJSON
                )
            )
        }

        var toolCalls: [ToolCall] = []
        for (ordinal, pending) in pendingTools.enumerated() {
            let parentID: MessageID
            if let external = pending.afterMessageExternalID,
               let id = messageIDByExternal[external]
            {
                parentID = id
            } else if let last = messages.last {
                parentID = last.id
            } else {
                continue
            }
            toolCalls.append(
                ToolCall(
                    id: .derived(messageID: parentID, ordinal: ordinal),
                    messageID: parentID,
                    toolName: pending.name,
                    argumentsJSON: pending.arguments,
                    resultJSON: pending.result,
                    startedAt: pending.startedAt,
                    finishedAt: pending.finishedAt,
                    exitCode: pending.exitCode
                )
            )
        }

        events.append(.progress(ImportProgress(discovered: 1, parsed: 1, quarantined: quarantined)))
        events.append(.conversation(conversation))
        for message in messages {
            events.append(.message(message))
        }
        for tool in toolCalls {
            events.append(.toolCall(tool))
        }
        return (events, quarantined)
    }

    private enum ClaudeCodeParseError: Error {
        case notObject
    }

    private struct ToolUsePart {
        var callID: String
        var name: String
        var arguments: Data
    }

    private struct ToolResultPart {
        var callID: String?
        var resultData: Data
        var isError: Bool
    }

    private static func sessionIDFromFilename(_ path: String) -> String? {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if UUID(uuidString: name) != nil { return name }
        return nil
    }

    private static func userText(_ content: Any?) -> String? {
        if let string = content as? String { return string }
        guard let parts = content as? [Any] else { return nil }
        let texts = parts.compactMap { part -> String? in
            guard let dict = part as? [String: Any] else {
                return part as? String
            }
            let type = dict["type"] as? String
            if type == "tool_result" { return nil }
            if let text = dict["text"] as? String { return text }
            return nil
        }
        let joined = texts.joined(separator: "\n\n")
        return joined.isEmpty ? nil : joined
    }

    private static func assistantText(_ content: Any?) -> String {
        guard let parts = content as? [Any] else {
            return content as? String ?? ""
        }
        return parts.compactMap { part -> String? in
            guard let dict = part as? [String: Any] else { return part as? String }
            let type = dict["type"] as? String ?? ""
            guard type == "text" || type == "fallback" else { return nil }
            return dict["text"] as? String
        }.joined(separator: "\n\n")
    }

    private static func thinkingText(_ content: Any?) -> String? {
        guard let parts = content as? [Any] else { return nil }
        let texts = parts.compactMap { part -> String? in
            guard let dict = part as? [String: Any] else { return nil }
            let type = dict["type"] as? String ?? ""
            guard type == "thinking" else { return nil }
            return (dict["thinking"] as? String) ?? (dict["text"] as? String)
        }
        let joined = texts.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private static func toolUseParts(_ content: Any?) -> [ToolUsePart] {
        guard let parts = content as? [Any] else { return [] }
        return parts.compactMap { part -> ToolUsePart? in
            guard let dict = part as? [String: Any],
                  (dict["type"] as? String) == "tool_use"
            else { return nil }
            let callID = (dict["id"] as? String) ?? UUID().uuidString
            let name = (dict["name"] as? String) ?? "tool"
            let arguments = jsonData(dict["input"]) ?? Data("{}".utf8)
            return ToolUsePart(callID: callID, name: name, arguments: arguments)
        }
    }

    private static func toolResultParts(_ content: Any?) -> [ToolResultPart] {
        guard let parts = content as? [Any] else { return [] }
        return parts.compactMap { part -> ToolResultPart? in
            guard let dict = part as? [String: Any],
                  (dict["type"] as? String) == "tool_result"
            else { return nil }
            let callID = dict["tool_use_id"] as? String
            let isError = dict["is_error"] as? Bool ?? false
            let resultData: Data
            if let data = jsonData(dict["content"]) {
                resultData = data
            } else if let string = dict["content"] as? String {
                resultData = Data(string.utf8)
            } else {
                resultData = Data()
            }
            return ToolResultPart(callID: callID, resultData: resultData, isError: isError)
        }
    }

    private static func jsonData(_ value: Any?) -> Data? {
        guard let value else { return nil }
        if let string = value as? String { return Data(string.utf8) }
        guard JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoPlain = Date.ISO8601FormatStyle()

    private static func date(from value: Any?) -> Date? {
        if let s = value as? String {
            // Value-type styles: building an ISO8601DateFormatter per line dominated parsing.
            if let d = try? Date(s, strategy: isoFractional) { return d }
            return try? Date(s, strategy: isoPlain)
        }
        if let d = value as? Double { return Date(timeIntervalSince1970: d) }
        return nil
    }

    private static func stableID<T: ThreadVaultID>(_ type: T.Type, _ seed: String) -> T {
        let maybeUUID = seed.split(separator: ".").last.map(String.init) ?? seed
        if let uuid = UUID(uuidString: maybeUUID) {
            return T(rawValue: uuid)
        }
        return hashedID(type, seed)
    }

    private static func hashedID<T: ThreadVaultID>(_ type: T.Type, _ seed: String) -> T {
        let hash = ContentHasher.hash(seed).rawValue
        let hex = String(hash.prefix(32))
        let chars = Array(hex)
        func slice(_ r: Range<Int>) -> String { String(chars[r]) }
        let formatted =
            "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return T(rawValue: UUID(uuidString: formatted) ?? UUID())
    }
}
