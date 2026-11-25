import AdapterCore
import Foundation
import ThreadVaultDomain

public enum CodexRolloutParser {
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
        var repoURL: URL?
        var model: String?
        var title = "Codex session"
        var createdAt = Date()
        var updatedAt = Date()

        struct PendingMessage {
            var role: MessageRole
            var text: String
            var externalID: String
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
        var lastMessageExternalID: String?
        var sequence = 0

        for (lineNumber, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let lineData = Data(line.utf8)
            let object: [String: Any]
            do {
                guard let parsed = try JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    throw CodexParseError.notObject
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

            let type = object["type"] as? String ?? ""
            let payload = object["payload"] as? [String: Any] ?? [:]
            if let ts = date(from: object["timestamp"]) {
                if pendingMessages.isEmpty { createdAt = ts }
                updatedAt = ts
            }

            switch type {
            case "session_meta":
                if let id = (payload["session_id"] as? String) ?? (payload["id"] as? String) {
                    sessionID = id
                }
                cwd = payload["cwd"] as? String
                model = payload["model_provider"] as? String
                if let git = payload["git"] as? [String: Any] {
                    branch = git["branch"] as? String
                    if let url = git["repository_url"] as? String {
                        repoURL = URL(string: url)
                    }
                }
                if let cwd, !cwd.isEmpty {
                    title = "Codex — \(URL(fileURLWithPath: cwd).lastPathComponent)"
                }

            case "response_item":
                let itemType = payload["type"] as? String ?? ""
                switch itemType {
                case "message":
                    let role = mapRole(payload["role"] as? String)
                    let body = contentText(payload["content"])
                    let externalID = (payload["id"] as? String) ?? "msg-\(sequence)"
                    pendingMessages.append(
                        PendingMessage(
                            role: role,
                            text: body,
                            externalID: externalID,
                            createdAt: date(from: object["timestamp"]) ?? updatedAt,
                            rawJSON: lineData,
                            model: model
                        )
                    )
                    lastMessageExternalID = externalID
                    sequence += 1

                case "reasoning":
                    let body = reasoningText(payload)
                    guard !body.isEmpty else { break }
                    let externalID = (payload["id"] as? String) ?? "rs-\(sequence)"
                    pendingMessages.append(
                        PendingMessage(
                            role: .thinking,
                            text: body,
                            externalID: externalID,
                            createdAt: date(from: object["timestamp"]) ?? updatedAt,
                            rawJSON: lineData,
                            model: nil
                        )
                    )
                    lastMessageExternalID = externalID
                    sequence += 1

                case "custom_tool_call", "function_call":
                    let callID = (payload["call_id"] as? String)
                        ?? (payload["id"] as? String)
                        ?? "call-\(sequence)"
                    let name = (payload["name"] as? String) ?? "tool"
                    let args = (payload["input"] as? String)
                        ?? (payload["arguments"] as? String)
                        ?? "{}"
                    toolIndexByCallID[callID] = pendingTools.count
                    pendingTools.append(
                        PendingTool(
                            callID: callID,
                            name: name,
                            arguments: Data(args.utf8),
                            startedAt: date(from: object["timestamp"]),
                            afterMessageExternalID: lastMessageExternalID
                        )
                    )

                case "custom_tool_call_output", "function_call_output":
                    let callID = (payload["call_id"] as? String) ?? ""
                    let output = contentText(payload["output"])
                    if let index = toolIndexByCallID[callID], pendingTools.indices.contains(index) {
                        pendingTools[index].result = Data(output.utf8)
                        pendingTools[index].finishedAt = date(from: object["timestamp"])
                        if let status = payload["status"] as? String, status == "failed" {
                            pendingTools[index].exitCode = 1
                        } else {
                            pendingTools[index].exitCode = 0
                        }
                    }

                default:
                    break
                }

            default:
                break
            }
        }

        let conversationID = stableID(ConversationID.self, "codex.session.\(sessionID)")
        let locator = SourceLocator(
            provider: .codex,
            externalConversationID: sessionID,
            localFilePath: sourceFile,
            workspacePath: cwd,
            sessionID: sessionID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .codex,
            externalID: sessionID,
            title: title,
            createdAt: createdAt,
            updatedAt: updatedAt,
            model: model,
            workspacePath: cwd,
            repositoryURL: repoURL,
            branchName: branch,
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash(data)
        )

        var messages: [Message] = []
        var messageIDByExternal: [String: MessageID] = [:]
        var previousMessageID: MessageID?
        for (index, pending) in pendingMessages.enumerated() {
            let messageID = stableID(
                MessageID.self,
                "codex.message.\(sessionID).\(pending.externalID)"
            )
            messageIDByExternal[pending.externalID] = messageID
            messages.append(
                Message(
                    id: messageID,
                    conversationID: conversationID,
                    externalID: pending.externalID,
                    parentMessageID: previousMessageID,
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
            previousMessageID = messageID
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

    private enum CodexParseError: Error {
        case notObject
    }

    private static func sessionIDFromFilename(_ path: String) -> String? {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard let range = name.range(
            of: #"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$"#,
            options: .regularExpression
        ) else {
            return nil
        }
        return String(name[range])
    }

    private static func mapRole(_ raw: String?) -> MessageRole {
        switch (raw ?? "").lowercased() {
        case "user": return .user
        case "assistant": return .assistant
        case "system", "developer": return .system
        case "tool": return .tool
        default: return MessageRole(rawRole: raw ?? "unknown")
        }
    }

    private static func contentText(_ value: Any?) -> String {
        if let string = value as? String { return string }
        guard let parts = value as? [Any] else { return "" }
        return parts.compactMap { part -> String? in
            if let string = part as? String { return string }
            if let dict = part as? [String: Any], let text = dict["text"] as? String {
                return text
            }
            return nil
        }.joined(separator: "\n\n")
    }

    private static func reasoningText(_ payload: [String: Any]) -> String {
        if let summary = payload["summary"] as? [[String: Any]] {
            let texts = summary.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        return ""
    }

    private static func date(from value: Any?) -> Date? {
        if let s = value as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: s)
        }
        if let d = value as? Double { return Date(timeIntervalSince1970: d) }
        return nil
    }

    private static func stableID<T: ThreadVaultID>(_ type: T.Type, _ seed: String) -> T {
        let maybeUUID = seed.split(separator: ".").last.map(String.init) ?? seed
        if let uuid = UUID(uuidString: maybeUUID) {
            return T(rawValue: uuid)
        }
        let hash = ContentHasher.hash(seed).rawValue
        let hex = String(hash.prefix(32))
        let chars = Array(hex)
        func slice(_ r: Range<Int>) -> String { String(chars[r]) }
        let formatted =
            "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return T(rawValue: UUID(uuidString: formatted) ?? UUID())
    }
}
