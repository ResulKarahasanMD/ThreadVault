import AdapterCore
import Foundation
import ThreadVaultDomain

public enum GeminiTakeoutParser {
    public static let htmlJSONHint =
        "Gemini Takeout HTML is lossy; re-request Google Takeout for Gemini Apps as JSON (MyActivity.json)."

    public static func parseMyActivityJSON(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        errorDescription: "MyActivity.json is not valid JSON",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        guard let items = root as? [[String: Any]] else {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        errorDescription: "MyActivity.json must be a top-level array",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        events.append(.progress(ImportProgress(discovered: items.count)))

        let groups = groupItems(items)
        var quarantined = 0
        for (key, groupItems) in groups.sorted(by: { $0.key < $1.key }) {
            do {
                let parsed = try parseGroup(
                    key: key,
                    items: groupItems,
                    sourceFile: sourceFile
                )
                events.append(.conversation(parsed.conversation))
                for message in parsed.messages {
                    events.append(.message(message))
                }
            } catch {
                let rawBytes = (try? JSONSerialization.data(withJSONObject: groupItems)) ?? Data()
                events.append(
                    .quarantine(
                        QuarantineEvent(
                            adapterID: adapterID,
                            sourceFile: sourceFile,
                            errorDescription: "Gemini activity group parse failed: \(error.localizedDescription)",
                            rawBytes: rawBytes
                        )
                    )
                )
                quarantined += 1
            }
        }

        events.append(
            .progress(
                ImportProgress(
                    discovered: items.count,
                    parsed: groups.count - quarantined,
                    quarantined: quarantined
                )
            )
        )
        return (events, quarantined)
    }

    public static func parseMyActivityHTML(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> [NormalizedEvent] {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var events: [NormalizedEvent] = [
            .progress(ImportProgress(discovered: 1)),
            .quarantine(
                QuarantineEvent(
                    adapterID: adapterID,
                    sourceFile: sourceFile,
                    errorDescription: htmlJSONHint,
                    rawBytes: Data(htmlJSONHint.utf8)
                )
            ),
        ]

        // Tolerant scan: count rough "Prompted"/"Asked" markers without trusting HTML structure.
        let promptMatches = text.matches(of: #/(?i)(Prompted|Asked)\s+/#).count
        if promptMatches > 0 {
            events.append(
                .progress(
                    ImportProgress(discovered: promptMatches, parsed: 0, quarantined: 1)
                )
            )
        }
        return events
    }

    private struct Parsed {
        var conversation: Conversation
        var messages: [Message]
    }

    private enum ParseError: Error {
        case emptyGroup
    }

    private static func groupItems(_ items: [[String: Any]]) -> [String: [[String: Any]]] {
        var groups: [String: [[String: Any]]] = [:]
        for (index, item) in items.enumerated() {
            let key: String
            if let url = item["titleUrl"] as? String, let id = appID(from: url) {
                key = id
            } else {
                key = "singleton-\(index)"
            }
            groups[key, default: []].append(item)
        }
        return groups
    }

    private static func parseGroup(
        key: String,
        items: [[String: Any]],
        sourceFile: String
    ) throws -> Parsed {
        guard !items.isEmpty else { throw ParseError.emptyGroup }

        let sorted = items.sorted { lhs, rhs in
            (date(from: lhs["time"]) ?? .distantPast) < (date(from: rhs["time"]) ?? .distantPast)
        }
        let first = sorted[0]
        let last = sorted[sorted.count - 1]
        let titleURL = (first["titleUrl"] as? String).flatMap(URL.init(string:))
        let createdAt = date(from: first["time"]) ?? Date(timeIntervalSince1970: 0)
        let updatedAt = date(from: last["time"]) ?? createdAt
        let titleSeed = cleanUserTitle(first["title"] as? String) ?? "Gemini activity"
        let title = sorted.count > 1 ? "\(titleSeed) (+\(sorted.count - 1))" : titleSeed

        let conversationID = stableID(ConversationID.self, "gemini.takeout.\(key)")
        let locator = SourceLocator(
            provider: .gemini,
            externalConversationID: key,
            localFilePath: sourceFile,
            originalURL: titleURL,
            sessionID: key
        )
        let rawHash = ContentHasher.hash(
            (try? JSONSerialization.data(withJSONObject: sorted)) ?? Data(key.utf8)
        )

        let conversation = Conversation(
            id: conversationID,
            provider: .gemini,
            externalID: key,
            title: title,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceLocator: locator,
            importMethod: .exportArchive,
            rawContentHash: rawHash
        )

        var messages: [Message] = []
        var previous: MessageID?
        var sequence = 0

        for item in sorted {
            let time = date(from: item["time"]) ?? createdAt
            if let userText = cleanUserTitle(item["title"] as? String), !userText.isEmpty {
                let externalID = "\(key)-u-\(sequence)"
                let messageID = stableID(MessageID.self, "gemini.message.\(externalID)")
                let rawJSON = (try? JSONSerialization.data(withJSONObject: item)) ?? Data()
                let message = Message(
                    id: messageID,
                    conversationID: conversationID,
                    externalID: externalID,
                    parentMessageID: previous,
                    role: .user,
                    contentMarkdown: userText,
                    createdAt: time,
                    sequenceNumber: sequence,
                    contentHash: ContentHasher.hashMessage(
                        role: .user,
                        text: userText,
                        externalID: externalID
                    ),
                    rawJSON: rawJSON
                )
                messages.append(message)
                previous = messageID
                sequence += 1
            }

            for subtitle in assistantTexts(from: item) {
                let externalID = "\(key)-a-\(sequence)"
                let messageID = stableID(MessageID.self, "gemini.message.\(externalID)")
                let rawJSON = (try? JSONSerialization.data(withJSONObject: item)) ?? Data()
                let message = Message(
                    id: messageID,
                    conversationID: conversationID,
                    externalID: externalID,
                    parentMessageID: previous,
                    role: .assistant,
                    contentMarkdown: subtitle,
                    createdAt: time.addingTimeInterval(1),
                    sequenceNumber: sequence,
                    contentHash: ContentHasher.hashMessage(
                        role: .assistant,
                        text: subtitle,
                        externalID: externalID
                    ),
                    rawJSON: rawJSON
                )
                messages.append(message)
                previous = messageID
                sequence += 1
            }
        }

        return Parsed(conversation: conversation, messages: messages)
    }

    private static func assistantTexts(from item: [String: Any]) -> [String] {
        guard let subtitles = item["subtitles"] as? [[String: Any]] else { return [] }
        return subtitles.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            return cleanAssistant(name)
        }.filter { !$0.isEmpty }
    }

    private static func cleanUserTitle(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let prefixes = ["Prompted ", "Asked ", "Said ", "Searched for "]
        for prefix in prefixes where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanAssistant(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Gemini said: ", "Bard said: ", "Google said: "] {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
                break
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appID(from urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if let appIndex = parts.firstIndex(of: "app"), appIndex + 1 < parts.count {
            return parts[appIndex + 1]
        }
        return urlString
    }

    private static func date(from value: Any?) -> Date? {
        if let d = value as? Double { return Date(timeIntervalSince1970: d) }
        if let s = value as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: s)
        }
        return nil
    }

    private static func stableID<T: ThreadVaultID>(_ type: T.Type, _ seed: String) -> T {
        let hash = ContentHasher.hash(seed).rawValue
        let hex = String(hash.prefix(32))
        let chars = Array(hex)
        func slice(_ r: Range<Int>) -> String { String(chars[r]) }
        let formatted =
            "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return T(rawValue: UUID(uuidString: formatted) ?? UUID())
    }
}
