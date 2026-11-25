import AdapterCore
import Foundation
import ThreadVaultDomain

/// Parses Antigravity brain transcripts:
/// `~/.gemini/antigravity(-ide)?/brain/<cascade-id>/.system_generated/logs/transcript.jsonl`
///
/// `state.vscdb` and `conversations/*.db` hold protobuf blobs and stay opaque.
public enum AntigravityTranscriptParser {
    public static func parseJSONL(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        let cascadeID = cascadeIDFromPath(sourceFile) ?? UUID().uuidString
        let createdAtFallback = fileDate(sourceFile) ?? Date()
        var createdAt = createdAtFallback
        var updatedAt = createdAtFallback
        var title: String?
        var sequence = 0
        var sawFirstTimestamp = false

        let conversationID = ConversationID()
        var pendingMessages: [(
            role: MessageRole,
            text: String,
            externalID: String,
            createdAt: Date,
            rawJSON: Data
        )] = []
        var pendingTools: [(
            name: String,
            arguments: Data,
            afterMessageExternalID: String,
            raw: Data
        )] = []

        for (lineNumber, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let lineData = Data(line.utf8)

            let object: [String: Any]
            do {
                guard let parsed = try JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    throw AntigravityParseError.notObject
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

            let type = (object["type"] as? String) ?? ""
            let source = (object["source"] as? String) ?? ""
            let stamp = parseDate(object["created_at"] as? String) ?? createdAtFallback.addingTimeInterval(TimeInterval(lineNumber))
            if !sawFirstTimestamp {
                createdAt = stamp
                sawFirstTimestamp = true
            }
            updatedAt = stamp

            let externalID = "\(cascadeID):\(lineNumber + 1)"

            switch type {
            case "USER_INPUT":
                let rawContent = (object["content"] as? String) ?? ""
                let body = extractUserRequest(rawContent)
                if body.isEmpty { continue }
                if title == nil {
                    title = String(body.prefix(80)).replacingOccurrences(of: "\n", with: " ")
                }
                pendingMessages.append(
                    (
                        role: .user,
                        text: body,
                        externalID: externalID,
                        createdAt: stamp,
                        rawJSON: lineData
                    )
                )

            case "PLANNER_RESPONSE":
                if let toolCalls = object["tool_calls"] as? [[String: Any]] {
                    for call in toolCalls {
                        let name = (call["name"] as? String) ?? "tool"
                        let args = call["args"] ?? call["arguments"]
                        let argsData: Data
                        if let args {
                            argsData = (try? JSONSerialization.data(withJSONObject: args)) ?? Data()
                        } else {
                            argsData = Data()
                        }
                        let raw = (try? JSONSerialization.data(withJSONObject: call)) ?? lineData
                        pendingTools.append(
                            (
                                name: name,
                                arguments: argsData,
                                afterMessageExternalID: externalID,
                                raw: raw
                            )
                        )
                    }
                    // Keep a placeholder assistant row so tool calls attach to a message.
                    pendingMessages.append(
                        (
                            role: .assistant,
                            text: "",
                            externalID: externalID,
                            createdAt: stamp,
                            rawJSON: lineData
                        )
                    )
                } else if let content = object["content"] as? String, !content.isEmpty {
                    pendingMessages.append(
                        (
                            role: .assistant,
                            text: content,
                            externalID: externalID,
                            createdAt: stamp,
                            rawJSON: lineData
                        )
                    )
                }

            case "VIEW_FILE", "RUN_COMMAND", "SEARCH", "EDIT_FILE", "BROWSER", "MCP_TOOL":
                // Tool execution steps — summarize rather than importing huge payloads.
                let summary = toolStepSummary(type: type, object: object)
                pendingMessages.append(
                    (
                        role: .tool,
                        text: summary,
                        externalID: externalID,
                        createdAt: stamp,
                        rawJSON: lineData
                    )
                )
                pendingTools.append(
                    (
                        name: type.lowercased(),
                        arguments: Data(),
                        afterMessageExternalID: externalID,
                        raw: lineData
                    )
                )

            case "CONVERSATION_HISTORY", "KNOWLEDGE_ARTIFACTS":
                // System scaffolding without user-visible text.
                break

            default:
                // Unknown step types: import textual content when present.
                if source == "SYSTEM" { break }
                if let content = object["content"] as? String, !content.isEmpty {
                    let role: MessageRole = source == "USER_EXPLICIT" || source == "USER" ? .user : .assistant
                    pendingMessages.append(
                        (
                            role: role,
                            text: content,
                            externalID: externalID,
                            createdAt: stamp,
                            rawJSON: lineData
                        )
                    )
                }
            }
        }

        let displayTitle: String = {
            if let title, !title.isEmpty { return title }
            return "Antigravity \(cascadeID.prefix(8))"
        }()

        let locator = SourceLocator(
            provider: .antigravity,
            externalConversationID: cascadeID,
            localFilePath: sourceFile,
            workspacePath: nil,
            sessionID: cascadeID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .antigravity,
            externalID: cascadeID,
            title: displayTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            workspacePath: nil,
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash(data)
        )
        events.append(.conversation(conversation))

        var messageIDByExternal: [String: MessageID] = [:]
        for pending in pendingMessages {
            // externalID is "<cascade>:<line>", so the ID is stable across re-imports.
            let messageID = MessageID.derived(fromSeed: "antigravity.message.\(pending.externalID)")
            messageIDByExternal[pending.externalID] = messageID
            let message = Message(
                id: messageID,
                conversationID: conversationID,
                externalID: pending.externalID,
                role: pending.role,
                contentMarkdown: pending.text,
                createdAt: pending.createdAt,
                sequenceNumber: sequence,
                contentHash: ContentHasher.hashMessage(
                    role: pending.role,
                    text: pending.text,
                    externalID: pending.externalID
                ),
                rawJSON: pending.rawJSON
            )
            sequence += 1
            events.append(.message(message))
        }

        for (ordinal, tool) in pendingTools.enumerated() {
            let messageID = messageIDByExternal[tool.afterMessageExternalID] ?? MessageID()
            let toolCall = ToolCall(
                id: .derived(messageID: messageID, ordinal: ordinal),
                messageID: messageID,
                toolName: tool.name,
                argumentsJSON: tool.arguments,
                resultJSON: nil,
                startedAt: createdAt,
                finishedAt: nil,
                exitCode: nil
            )
            events.append(.toolCall(toolCall))
        }

        events.append(
            .progress(
                ImportProgress(
                    discovered: 1,
                    parsed: pendingMessages.count,
                    quarantined: quarantined
                )
            )
        )

        return (events, quarantined)
    }

    public static func cascadeIDFromPath(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        // …/brain/<uuid>/.system_generated/logs/transcript.jsonl
        if let brainIdx = parts.firstIndex(of: "brain"), brainIdx + 1 < parts.count {
            let id = parts[brainIdx + 1]
            if id.count >= 8 { return id }
        }
        return nil
    }

    /// Prefer `transcript.jsonl`; fall back to `transcript_full.jsonl`.
    public static func preferredTranscript(in cascadeDir: URL) -> URL? {
        let logs = cascadeDir
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        let primary = logs.appendingPathComponent("transcript.jsonl")
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        let full = logs.appendingPathComponent("transcript_full.jsonl")
        if FileManager.default.fileExists(atPath: full.path) { return full }
        return nil
    }

    // MARK: - Private

    public static func extractUserRequest(_ raw: String) -> String {
        if let start = raw.range(of: "<USER_REQUEST>"),
           let end = raw.range(of: "</USER_REQUEST>", range: start.upperBound..<raw.endIndex)
        {
            return raw[start.upperBound..<end.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func toolStepSummary(type: String, object: [String: Any]) -> String {
        if let content = object["content"] as? String, !content.isEmpty {
            let firstLine = content.split(separator: "\n", omittingEmptySubsequences: false)
                .prefix(4)
                .joined(separator: "\n")
            if firstLine.count > 400 {
                return String(firstLine.prefix(400)) + "…"
            }
            return firstLine
        }
        return type
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: raw) { return d }
        let basic = ISO8601DateFormatter()
        return basic.date(from: raw)
    }

    private static func fileDate(_ path: String) -> Date? {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }
}

private enum AntigravityParseError: Error {
    case notObject
}
