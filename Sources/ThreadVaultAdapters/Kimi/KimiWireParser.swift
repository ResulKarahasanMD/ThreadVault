import AdapterCore
import Foundation
import ThreadVaultDomain

/// Parses Kimi Code agent-core `wire.jsonl` (records under `agents/*/wire.jsonl`).
///
/// Message turns come from `context.append_message` with kosong-shaped
/// `{ role, content[], toolCalls[] }`. Other record types are skipped.
/// Live bootstrap records (`metadata` / `config.update` / `tools.*`, protocol 1.4)
/// verified 2026-07-24; multi-turn still covered by synthetic fixtures (CLI login required
/// for a live prompt capture).
public enum KimiWireParser {
    public static func parseJSONL(
        data: Data,
        sourceFile: String,
        adapterID: String,
        importMethod: ImportMethod = .localSession
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        let meta = loadSessionMeta(nearWire: sourceFile)
        let sessionID = meta.sessionID
            ?? sessionIDFromPath(sourceFile)
            ?? UUID().uuidString
        let createdAt = meta.createdAt ?? fileDate(sourceFile) ?? Date()
        var updatedAt = meta.updatedAt ?? createdAt
        var title = meta.title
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
                    throw KimiParseError.notObject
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
            switch type {
            case "context.append_message":
                guard let messageObj = object["message"] as? [String: Any] else {
                    events.append(
                        .quarantine(
                            QuarantineEvent(
                                adapterID: adapterID,
                                sourceFile: sourceFile,
                                sourceLineNumber: lineNumber + 1,
                                errorDescription: "context.append_message missing message",
                                rawBytes: lineData
                            )
                        )
                    )
                    quarantined += 1
                    continue
                }
                let roleRaw = (messageObj["role"] as? String) ?? ""
                let role = MessageRole(rawRole: roleRaw)
                let externalID = "\(sessionID):\(lineNumber + 1)"
                let extracted = extractContent(messageObj)
                let stamp = recordDate(object, fallback: createdAt, lineNumber: lineNumber)

                if title == nil, role == .user, !extracted.text.isEmpty {
                    title = String(extracted.text.prefix(80))
                        .replacingOccurrences(of: "\n", with: " ")
                }

                // Prefer dedicated thinking messages when think parts are present.
                if !extracted.thinking.isEmpty {
                    pendingMessages.append(
                        (
                            role: .thinking,
                            text: extracted.thinking,
                            externalID: "\(externalID):think",
                            createdAt: stamp,
                            rawJSON: lineData
                        )
                    )
                }

                if !extracted.text.isEmpty
                    || role == .assistant
                    || role == .user
                    || role == .tool
                    || role == .system
                {
                    pendingMessages.append(
                        (
                            role: role == .unknown(roleRaw) && roleRaw.isEmpty
                                ? .unknown("missing")
                                : role,
                            text: extracted.text,
                            externalID: externalID,
                            createdAt: stamp,
                            rawJSON: lineData
                        )
                    )
                    updatedAt = stamp
                }

                for tool in extracted.tools {
                    pendingTools.append(
                        (
                            name: tool.name,
                            arguments: tool.arguments,
                            afterMessageExternalID: externalID,
                            raw: tool.raw
                        )
                    )
                }

            case "turn.prompt", "turn.steer":
                // User input is also persisted via context.append_message; skip to avoid dupes.
                break
            default:
                // metadata, config.update, tools.*, llm.*, goal.*, etc. — ignore.
                break
            }
        }

        let displayTitle: String = {
            if let title, !title.isEmpty { return title }
            return "Kimi \(sessionID.replacingOccurrences(of: "session_", with: "").prefix(8))"
        }()

        let locator = SourceLocator(
            provider: .kimi,
            externalConversationID: sessionID,
            localFilePath: sourceFile,
            workspacePath: meta.workDir,
            sessionID: sessionID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .kimi,
            externalID: sessionID,
            title: displayTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            workspacePath: meta.workDir,
            sourceLocator: locator,
            importMethod: importMethod,
            rawContentHash: ContentHasher.hash(data)
        )
        events.append(.conversation(conversation))

        var messageIDByExternal: [String: MessageID] = [:]
        for pending in pendingMessages {
            // externalID is "<session>:<line>[:think]", so the ID is stable across re-imports.
            let messageID = MessageID.derived(fromSeed: "kimi.message.\(pending.externalID)")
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
        let parts = path.split(separator: "/").map(String.init)
        if let session = parts.first(where: { $0.hasPrefix("session_") }) {
            return session
        }
        // Fixture / flat file: use parent dir or basename.
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().lastPathComponent
        if parent.hasPrefix("session_") { return parent }
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }

    // MARK: - Private

    private struct SessionMeta {
        var sessionID: String?
        var title: String?
        var workDir: String?
        var createdAt: Date?
        var updatedAt: Date?
    }

    private struct ExtractedContent {
        var text: String
        var thinking: String
        var tools: [(name: String, arguments: Data, raw: Data)]
    }

    private static func loadSessionMeta(nearWire path: String) -> SessionMeta {
        // …/session_*/agents/<id>/wire.jsonl → …/session_*/ (three parents up)
        // Same layout for `kimi export` ZIP/folder roots (manifest.json + state.json).
        let wireURL = URL(fileURLWithPath: path)
        let sessionDir = wireURL
            .deletingLastPathComponent() // wire.jsonl → agent id dir
            .deletingLastPathComponent() // → agents/
            .deletingLastPathComponent() // → session_* / export root
        var meta = SessionMeta()

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoBasic = ISO8601DateFormatter()

        let stateURL = sessionDir.appendingPathComponent("state.json")
        if let data = try? Data(contentsOf: stateURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            meta.title = object["title"] as? String
            meta.workDir = object["workDir"] as? String
            if let created = object["createdAt"] as? String {
                meta.createdAt = iso.date(from: created) ?? isoBasic.date(from: created)
            }
            if let updated = object["updatedAt"] as? String {
                meta.updatedAt = iso.date(from: updated) ?? isoBasic.date(from: updated)
            }
        }

        let manifestURL = sessionDir.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let sessionID = object["sessionId"] as? String, !sessionID.isEmpty {
                meta.sessionID = sessionID
            }
            if meta.title == nil || meta.title?.isEmpty == true {
                meta.title = object["title"] as? String
            }
            if meta.workDir == nil {
                meta.workDir = object["workspaceDir"] as? String
            }
            if meta.createdAt == nil, let exported = object["exportedAt"] as? String {
                meta.createdAt = iso.date(from: exported) ?? isoBasic.date(from: exported)
            }
        }

        return meta
    }

    private static func extractContent(_ message: [String: Any]) -> ExtractedContent {
        var textParts: [String] = []
        var thinkParts: [String] = []
        var tools: [(name: String, arguments: Data, raw: Data)] = []

        if let content = message["content"] as? [[String: Any]] {
            for part in content {
                let partType = (part["type"] as? String) ?? ""
                switch partType {
                case "text":
                    if let t = part["text"] as? String, !t.isEmpty {
                        textParts.append(t)
                    }
                case "think":
                    if let t = part["think"] as? String, !t.isEmpty {
                        thinkParts.append(t)
                    }
                default:
                    break
                }
            }
        } else if let s = message["content"] as? String, !s.isEmpty {
            textParts.append(s)
        }

        if let toolCalls = message["toolCalls"] as? [[String: Any]] {
            for call in toolCalls {
                let name = (call["name"] as? String) ?? "tool"
                let argsValue = call["arguments"]
                let argsData: Data
                if let s = argsValue as? String {
                    argsData = Data(s.utf8)
                } else if let argsValue {
                    argsData = (try? JSONSerialization.data(withJSONObject: argsValue)) ?? Data()
                } else {
                    argsData = Data()
                }
                let raw = (try? JSONSerialization.data(withJSONObject: call)) ?? Data()
                tools.append((name: name, arguments: argsData, raw: raw))
            }
        }

        return ExtractedContent(
            text: textParts.joined(separator: "\n\n"),
            thinking: thinkParts.joined(separator: "\n\n"),
            tools: tools
        )
    }

    private static func recordDate(_ object: [String: Any], fallback: Date, lineNumber: Int) -> Date {
        if let ms = object["time"] as? Double {
            // agent-core uses epoch ms for `time` on many records.
            if ms > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: ms / 1000)
            }
            return Date(timeIntervalSince1970: ms)
        }
        if let ms = object["time"] as? Int {
            let value = Double(ms)
            if value > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: value / 1000)
            }
            return Date(timeIntervalSince1970: value)
        }
        return fallback.addingTimeInterval(TimeInterval(lineNumber))
    }

    private static func fileDate(_ path: String) -> Date? {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }
}

private enum KimiParseError: Error {
    case notObject
}
