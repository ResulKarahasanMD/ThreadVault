import AdapterCore
import Foundation
import ThreadVaultDomain

public enum GeminiCLISessionParser {
    public static func parse(
        data: Data,
        sourceFile: String,
        adapterID: String,
        workspacePath: String? = nil
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        if sourceFile.hasSuffix(".jsonl") || looksLikeJSONL(data) {
            return parseJSONL(
                data: data,
                sourceFile: sourceFile,
                adapterID: adapterID,
                workspacePath: workspacePath
            )
        }
        return parseLegacyJSON(
            data: data,
            sourceFile: sourceFile,
            adapterID: adapterID,
            workspacePath: workspacePath
        )
    }

    public static func parseJSONL(
        data: Data,
        sourceFile: String,
        adapterID: String,
        workspacePath: String? = nil
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        var sessionID = sessionIDFromFilename(sourceFile) ?? UUID().uuidString
        var projectHash: String?
        var summary: String?
        var startTime = Date()
        var lastUpdated = Date()
        var sawStart = false
        var messagesByID: [String: [String: Any]] = [:]
        var messageOrder: [String] = []

        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        for (lineNumber, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let lineData = Data(line.utf8)
            let object: [String: Any]
            do {
                guard let parsed = try JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    throw GeminiCLIParseError.notObject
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

            if let rewindID = object["$rewindTo"] as? String {
                if let idx = messageOrder.firstIndex(of: rewindID) {
                    let removed = messageOrder[idx...]
                    for id in removed { messagesByID.removeValue(forKey: id) }
                    messageOrder.removeSubrange(idx...)
                } else {
                    messagesByID.removeAll()
                    messageOrder.removeAll()
                }
                continue
            }

            if let set = object["$set"] as? [String: Any] {
                applyMetadata(set, sessionID: &sessionID, projectHash: &projectHash, summary: &summary,
                             startTime: &startTime, lastUpdated: &lastUpdated, sawStart: &sawStart)
                if let msgs = set["messages"] as? [[String: Any]] {
                    messagesByID.removeAll()
                    messageOrder.removeAll()
                    for msg in msgs {
                        upsertMessage(msg, into: &messagesByID, order: &messageOrder)
                    }
                }
                continue
            }

            if object["sessionId"] is String, object["projectHash"] is String, object["id"] == nil {
                applyMetadata(object, sessionID: &sessionID, projectHash: &projectHash, summary: &summary,
                             startTime: &startTime, lastUpdated: &lastUpdated, sawStart: &sawStart)
                if let msgs = object["messages"] as? [[String: Any]] {
                    for msg in msgs {
                        upsertMessage(msg, into: &messagesByID, order: &messageOrder)
                    }
                }
                continue
            }

            if object["id"] is String {
                upsertMessage(object, into: &messagesByID, order: &messageOrder)
                if let ts = date(from: object["timestamp"]) {
                    if !sawStart {
                        startTime = ts
                        sawStart = true
                    }
                    lastUpdated = ts
                }
                continue
            }
        }

        let ordered = messageOrder.compactMap { messagesByID[$0] }
        return emit(
            messages: ordered,
            sessionID: sessionID,
            summary: summary,
            startTime: startTime,
            lastUpdated: lastUpdated,
            sourceFile: sourceFile,
            adapterID: adapterID,
            workspacePath: workspacePath,
            rawData: data,
            preexistingEvents: events,
            quarantined: quarantined
        )
    }

    public static func parseLegacyJSON(
        data: Data,
        sourceFile: String,
        adapterID: String,
        workspacePath: String? = nil
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sessionID = object["sessionId"] as? String
            else {
                return (
                    [
                        .quarantine(
                            QuarantineEvent(
                                adapterID: adapterID,
                                sourceFile: sourceFile,
                                sourceLineNumber: nil,
                                errorDescription: "invalid legacy Gemini session JSON",
                                rawBytes: data
                            )
                        ),
                    ],
                    1
                )
            }
            let messages = object["messages"] as? [[String: Any]] ?? []
            return emit(
                messages: messages,
                sessionID: sessionID,
                summary: object["summary"] as? String,
                startTime: date(from: object["startTime"]) ?? Date(),
                lastUpdated: date(from: object["lastUpdated"]) ?? Date(),
                sourceFile: sourceFile,
                adapterID: adapterID,
                workspacePath: workspacePath,
                rawData: data,
                preexistingEvents: [],
                quarantined: 0
            )
        } catch {
            return (
                [
                    .quarantine(
                        QuarantineEvent(
                            adapterID: adapterID,
                            sourceFile: sourceFile,
                            sourceLineNumber: nil,
                            errorDescription: "invalid legacy Gemini session JSON",
                            rawBytes: data
                        )
                    ),
                ],
                1
            )
        }
    }

    // MARK: - Emit

    private static func emit(
        messages: [[String: Any]],
        sessionID: String,
        summary: String?,
        startTime: Date,
        lastUpdated: Date,
        sourceFile: String,
        adapterID: String,
        workspacePath: String?,
        rawData: Data,
        preexistingEvents: [NormalizedEvent],
        quarantined: Int
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events = preexistingEvents
        var model: String?
        var pendingMessages: [(
            role: MessageRole,
            text: String,
            externalID: String,
            createdAt: Date,
            rawJSON: Data,
            model: String?
        )] = []
        var pendingTools: [(
            callID: String,
            name: String,
            arguments: Data,
            result: Data?,
            startedAt: Date?,
            finishedAt: Date?,
            exitCode: Int?,
            afterMessageExternalID: String
        )] = []

        for message in messages {
            let type = message["type"] as? String ?? ""
            let id = message["id"] as? String ?? UUID().uuidString
            let ts = date(from: message["timestamp"]) ?? lastUpdated
            let rawJSON = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()

            switch type {
            case "user":
                let body = preferredText(message)
                guard !shouldSkipUserContent(body), !body.isEmpty else { continue }
                pendingMessages.append((.user, body, id, ts, rawJSON, nil))

            case "gemini":
                if let m = message["model"] as? String { model = m }
                if let thoughts = message["thoughts"] as? [[String: Any]] {
                    let thinking = thoughts.compactMap { thought -> String? in
                        let subject = thought["subject"] as? String ?? ""
                        let description = thought["description"] as? String ?? ""
                        let joined = [subject, description].filter { !$0.isEmpty }.joined(separator: ": ")
                        return joined.isEmpty ? nil : joined
                    }.joined(separator: "\n")
                    if !thinking.isEmpty {
                        pendingMessages.append((.thinking, thinking, "\(id)-thinking", ts, rawJSON, nil))
                    }
                }
                let body = preferredText(message)
                let tools = message["toolCalls"] as? [[String: Any]] ?? []
                if !body.isEmpty || !tools.isEmpty {
                    pendingMessages.append((.assistant, body, id, ts, rawJSON, model))
                }
                for tool in tools {
                    let callID = (tool["id"] as? String) ?? UUID().uuidString
                    let name = (tool["displayName"] as? String) ?? (tool["name"] as? String) ?? "tool"
                    let args = jsonData(tool["args"]) ?? Data("{}".utf8)
                    let result = jsonData(tool["result"]) ?? textData(tool["resultDisplay"])
                    let status = (tool["status"] as? String ?? "").lowercased()
                    let exitCode: Int? = {
                        switch status {
                        case "success": return 0
                        case "error", "failed", "cancelled": return 1
                        default: return result == nil ? nil : 0
                        }
                    }()
                    pendingTools.append(
                        (
                            callID,
                            name,
                            args,
                            result,
                            date(from: tool["timestamp"]) ?? ts,
                            date(from: tool["timestamp"]) ?? ts,
                            exitCode,
                            id
                        )
                    )
                }

            default:
                continue
            }
        }

        let title: String = {
            if let summary, !summary.isEmpty { return summary }
            if let firstUser = pendingMessages.first(where: { $0.role == .user })?.text {
                let trimmed = firstUser.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count > 72 {
                    return String(trimmed.prefix(69)) + "…"
                }
                return trimmed
            }
            if let workspacePath, !workspacePath.isEmpty {
                return "Gemini CLI — \(URL(fileURLWithPath: workspacePath).lastPathComponent)"
            }
            return "Gemini CLI session"
        }()

        let conversationID = stableID(ConversationID.self, "geminiCLI.session.\(sessionID)")
        let locator = SourceLocator(
            provider: .geminiCLI,
            externalConversationID: sessionID,
            localFilePath: sourceFile,
            workspacePath: workspacePath,
            sessionID: sessionID
        )
        let conversation = Conversation(
            id: conversationID,
            provider: .geminiCLI,
            externalID: sessionID,
            title: title,
            createdAt: startTime,
            updatedAt: lastUpdated,
            model: model,
            workspacePath: workspacePath,
            repositoryURL: nil,
            branchName: nil,
            sourceLocator: locator,
            importMethod: .localSession,
            rawContentHash: ContentHasher.hash(rawData)
        )

        var outMessages: [Message] = []
        var messageIDByExternal: [String: MessageID] = [:]
        var previousMessageID: MessageID?
        for (index, pending) in pendingMessages.enumerated() {
            let messageID = stableID(
                MessageID.self,
                "geminiCLI.message.\(sessionID).\(pending.externalID)"
            )
            messageIDByExternal[pending.externalID] = messageID
            outMessages.append(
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
            if let id = messageIDByExternal[pending.afterMessageExternalID] {
                parentID = id
            } else if let last = outMessages.last {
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
        for message in outMessages {
            events.append(.message(message))
        }
        for tool in toolCalls {
            events.append(.toolCall(tool))
        }
        return (events, quarantined)
    }

    // MARK: - Helpers

    private enum GeminiCLIParseError: Error {
        case notObject
    }

    private static func looksLikeJSONL(_ data: Data) -> Bool {
        guard let firstNewline = data.firstIndex(of: UInt8(ascii: "\n")) else { return false }
        let firstLine = data[..<firstNewline]
        return (try? JSONSerialization.jsonObject(with: Data(firstLine))) != nil
            && data.contains(UInt8(ascii: "\n"))
    }

    private static func sessionIDFromFilename(_ path: String) -> String? {
        // session-YYYY-…-<short8>.jsonl — prefer UUID inside if present; else nil
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if let range = name.range(
            of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#,
            options: .regularExpression
        ) {
            return String(name[range])
        }
        return nil
    }

    private static func applyMetadata(
        _ object: [String: Any],
        sessionID: inout String,
        projectHash: inout String?,
        summary: inout String?,
        startTime: inout Date,
        lastUpdated: inout Date,
        sawStart: inout Bool
    ) {
        if let id = object["sessionId"] as? String { sessionID = id }
        if let hash = object["projectHash"] as? String { projectHash = hash }
        if let s = object["summary"] as? String, !s.isEmpty { summary = s }
        if let ts = date(from: object["startTime"]) {
            startTime = ts
            sawStart = true
        }
        if let ts = date(from: object["lastUpdated"]) {
            lastUpdated = ts
        }
    }

    private static func upsertMessage(
        _ message: [String: Any],
        into map: inout [String: [String: Any]],
        order: inout [String]
    ) {
        guard let id = message["id"] as? String else { return }
        if map[id] == nil {
            order.append(id)
        }
        map[id] = message
    }

    private static func preferredText(_ message: [String: Any]) -> String {
        let display = partListText(message["displayContent"])
        if !display.isEmpty { return display }
        return partListText(message["content"])
    }

    private static func partListText(_ value: Any?) -> String {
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

    private static func shouldSkipUserContent(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<session_context>") || trimmed.hasPrefix("<hook_context>")
    }

    private static func jsonData(_ value: Any?) -> Data? {
        guard let value else { return nil }
        if let string = value as? String { return Data(string.utf8) }
        guard JSONSerialization.isValidJSONObject(value) else {
            // PartListUnion arrays of dicts are valid JSON objects for serialization
            if let arr = value as? [Any], JSONSerialization.isValidJSONObject(arr) {
                return try? JSONSerialization.data(withJSONObject: arr)
            }
            return nil
        }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    private static func textData(_ value: Any?) -> Data? {
        if let string = value as? String { return Data(string.utf8) }
        let text = partListText(value)
        return text.isEmpty ? nil : Data(text.utf8)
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
