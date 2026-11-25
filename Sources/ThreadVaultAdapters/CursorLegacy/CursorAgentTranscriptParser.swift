import AdapterCore
import Foundation
import ThreadVaultDomain

/// Parses Cursor Agent transcripts: `~/.cursor/projects/*/agent-transcripts/<id>/<id>.jsonl`.
///
/// Each line: `{ "role": "user"|"assistant", "message": { "content": [ { "type": "text"|"tool_use", ... } ] } }`.
public enum CursorAgentTranscriptParser {
    public static func parseJSONL(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        let sessionID = sessionIDFromPath(sourceFile) ?? UUID().uuidString
        let workspace = workspacePath(fromSourceFile: sourceFile)
        let createdAt = fileDate(sourceFile) ?? Date()
        var updatedAt = createdAt
        var title: String?
        var sequence = 0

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
                    throw CursorParseError.notObject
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

            let roleRaw = (object["role"] as? String) ?? ""
            let role = MessageRole(rawRole: roleRaw)
            guard let messageObj = object["message"] as? [String: Any] else {
                events.append(
                    .quarantine(
                        QuarantineEvent(
                            adapterID: adapterID,
                            sourceFile: sourceFile,
                            sourceLineNumber: lineNumber + 1,
                            errorDescription: "missing message object",
                            rawBytes: lineData
                        )
                    )
                )
                quarantined += 1
                continue
            }

            let externalID = "\(sessionID):\(lineNumber + 1)"
            var textParts: [String] = []
            let content = messageObj["content"]
            if let parts = content as? [[String: Any]] {
                for part in parts {
                    let partType = part["type"] as? String ?? ""
                    switch partType {
                    case "text":
                        if let t = part["text"] as? String, !t.isEmpty {
                            textParts.append(t)
                        }
                    case "tool_use":
                        let name = (part["name"] as? String) ?? "tool"
                        let input = part["input"]
                        let argsData: Data
                        if let input {
                            argsData = (try? JSONSerialization.data(withJSONObject: input)) ?? Data()
                        } else {
                            argsData = Data()
                        }
                        pendingTools.append(
                            (
                                name: name,
                                arguments: argsData,
                                afterMessageExternalID: externalID,
                                raw: (try? JSONSerialization.data(withJSONObject: part)) ?? lineData
                            )
                        )
                    default:
                        // Preserve unknown part types in raw only; don't fail the line.
                        break
                    }
                }
            } else if let s = content as? String, !s.isEmpty {
                textParts.append(s)
            }

            let body = textParts.joined(separator: "\n\n")
            if title == nil, role == .user, !body.isEmpty {
                title = String(body.prefix(80))
                    .replacingOccurrences(of: "\n", with: " ")
            }

            // Keep a message row even when only tool_use parts were present.
            if !body.isEmpty || role == .assistant || role == .user {
                pendingMessages.append(
                    (
                        role: role == .unknown(roleRaw) && roleRaw.isEmpty ? .unknown("missing") : role,
                        text: body.isEmpty && role == .assistant ? "" : body,
                        externalID: externalID,
                        createdAt: createdAt.addingTimeInterval(TimeInterval(lineNumber)),
                        rawJSON: lineData
                    )
                )
                updatedAt = createdAt.addingTimeInterval(TimeInterval(lineNumber))
            }
        }

        let displayTitle = (title?.isEmpty == false ? title! : "Cursor \(sessionID.prefix(8))")
        let locator = SourceLocator(
            provider: .cursor,
            externalConversationID: sessionID,
            localFilePath: sourceFile,
            workspacePath: workspace,
            sessionID: sessionID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .cursor,
            externalID: sessionID,
            title: displayTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            workspacePath: workspace,
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash(data)
        )
        events.append(.conversation(conversation))

        var messageIDByExternal: [String: MessageID] = [:]
        for pending in pendingMessages {
            // externalID is "<session>:<line>", so the ID is stable across re-imports.
            let messageID = MessageID.derived(fromSeed: "cursor.message.\(pending.externalID)")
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

    public static func sessionIDFromPath(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// Best-effort decode of Cursor's `Users-example-…` project slug → absolute path.
    public static func workspacePath(fromSourceFile path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let projectsIdx = parts.firstIndex(of: "projects"),
              projectsIdx + 1 < parts.count
        else { return nil }
        let slug = parts[projectsIdx + 1]
        if slug.hasPrefix("Users-") || slug.hasPrefix("home-") {
            return "/" + slug.replacingOccurrences(of: "-", with: "/")
        }
        return nil
    }

    private static func fileDate(_ path: String) -> Date? {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }
}

private enum CursorParseError: Error {
    case notObject
}
