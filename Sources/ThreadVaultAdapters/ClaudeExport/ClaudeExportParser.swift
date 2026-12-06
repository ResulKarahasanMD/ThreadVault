import AdapterCore
import Foundation
import ThreadVaultDomain

public enum ClaudeExportParser {
    public static func parseExportJSON(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        errorDescription: "Claude export is not valid JSON",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        let conversations: [[String: Any]]
        if let wrapped = root as? [String: Any],
           let array = wrapped["conversations"] as? [[String: Any]]
        {
            conversations = array
        } else if let array = root as? [[String: Any]] {
            conversations = array
        } else {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        errorDescription: "expected conversations array or {conversations:[…]}",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        events.append(.progress(ImportProgress(discovered: conversations.count)))

        for (index, raw) in conversations.enumerated() {
            do {
                let parsed = try parseConversation(raw, sourceFile: sourceFile, index: index)
                events.append(.conversation(parsed.conversation))
                for message in parsed.messages {
                    events.append(.message(message))
                }
                for attachment in parsed.attachments {
                    events.append(.attachment(attachment))
                }
            } catch {
                let rawBytes = (try? JSONSerialization.data(withJSONObject: raw)) ?? Data()
                events.append(
                    .quarantine(
                        QuarantineEvent(
                            adapterID: adapterID,
                            sourceFile: sourceFile,
                            sourceLineNumber: index,
                            errorDescription: "conversation parse failed: \(error.localizedDescription)",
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
                    discovered: conversations.count,
                    parsed: conversations.count - quarantined,
                    quarantined: quarantined
                )
            )
        )
        return (events, quarantined)
    }

    private struct Parsed {
        var conversation: Conversation
        var messages: [Message]
        var attachments: [Attachment]
    }

    private enum ParseError: Error {
        case missingMessages
        case missingID
    }

    private static func parseConversation(
        _ raw: [String: Any],
        sourceFile: String,
        index: Int
    ) throws -> Parsed {
        guard let chatMessages = raw["chat_messages"] as? [[String: Any]] else {
            throw ParseError.missingMessages
        }

        let externalID = (raw["uuid"] as? String)
            ?? (raw["id"] as? String)
            ?? "claude-\(index)"
        let title = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : "Untitled Claude conversation"
        let createdAt = date(from: raw["created_at"]) ?? Date(timeIntervalSince1970: 0)
        let updatedAt = date(from: raw["updated_at"]) ?? createdAt

        let conversationID = makeID(ConversationID.self, externalID, prefix: "claude.conversation")
        let locator = SourceLocator(
            provider: .claude,
            externalConversationID: externalID,
            localFilePath: sourceFile,
            originalURL: URL(string: "https://claude.ai/chat/\(externalID)")
        )
        let rawHash = ContentHasher.hash(
            (try? JSONSerialization.data(withJSONObject: raw)) ?? Data(externalID.utf8)
        )

        let conversation = Conversation(
            id: conversationID,
            provider: .claude,
            externalID: externalID,
            title: resolvedTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceLocator: locator,
            importMethod: .exportArchive,
            rawContentHash: rawHash
        )

        var messages: [Message] = []
        var attachments: [Attachment] = []
        var previousMessageID: MessageID?

        for (sequence, rawMessage) in chatMessages.enumerated() {
            let messageExternalID = (rawMessage["uuid"] as? String)
                ?? (rawMessage["id"] as? String)
                ?? "\(externalID)-\(sequence)"
            let messageID = makeID(MessageID.self, messageExternalID, prefix: "claude.message")
            let role = role(from: rawMessage)
            let contentMarkdown = markdown(from: rawMessage)
            let created = date(from: rawMessage["created_at"]) ?? createdAt
            let rawJSON = (try? JSONSerialization.data(withJSONObject: rawMessage)) ?? Data()

            let message = Message(
                id: messageID,
                conversationID: conversationID,
                externalID: messageExternalID,
                parentMessageID: previousMessageID,
                role: role,
                contentMarkdown: contentMarkdown,
                createdAt: created,
                sequenceNumber: sequence,
                contentHash: ContentHasher.hashMessage(
                    role: role,
                    text: contentMarkdown,
                    externalID: messageExternalID
                ),
                rawJSON: rawJSON
            )
            messages.append(message)

            if let attachmentList = rawMessage["attachments"] as? [[String: Any]] {
                for (ai, rawAttachment) in attachmentList.enumerated() {
                    let filename = (rawAttachment["file_name"] as? String)
                        ?? (rawAttachment["fileName"] as? String)
                        ?? "attachment-\(ai)"
                    let mime = (rawAttachment["file_type"] as? String)
                        ?? (rawAttachment["mime_type"] as? String)
                        ?? "application/octet-stream"
                    let size: Int64
                    if let n = rawAttachment["file_size"] as? Int {
                        size = Int64(n)
                    } else if let n = rawAttachment["file_size"] as? Int64 {
                        size = n
                    } else {
                        size = 0
                    }
                    let hashSeed = "\(externalID)|\(messageExternalID)|\(filename)|\(size)"
                    let contentHash = ContentHasher.hash(hashSeed)
                    attachments.append(
                        Attachment(
                            // Stable, so re-importing the same export updates the row
                            // instead of adding another copy.
                            id: makeID(
                                AttachmentID.self,
                                "\(externalID)|\(messageExternalID)|\(ai)|\(filename)",
                                prefix: "claude.attachment"
                            ),
                            conversationID: conversationID,
                            messageID: messageID,
                            filename: filename,
                            mimeType: mime,
                            size: size,
                            contentHash: contentHash,
                            localObjectPath: "pending/\(contentHash.rawValue)",
                            originalSource: sourceFile
                        )
                    )
                }
            }

            previousMessageID = messageID
        }

        return Parsed(conversation: conversation, messages: messages, attachments: attachments)
    }

    private static func role(from rawMessage: [String: Any]) -> MessageRole {
        if let content = rawMessage["content"] as? [[String: Any]],
           content.contains(where: { ($0["type"] as? String) == "thinking" }),
           content.allSatisfy({ ($0["type"] as? String) == "thinking" })
        {
            return .thinking
        }
        // Mixed content with thinking + text stays assistant; thinking blocks folded into markdown.
        let sender = (rawMessage["sender"] as? String) ?? "unknown"
        switch sender.lowercased() {
        case "human", "user": return .user
        case "assistant", "claude": return .assistant
        case "system": return .system
        default: return MessageRole(rawRole: sender)
        }
    }

    private static func markdown(from rawMessage: [String: Any]) -> String {
        if let content = rawMessage["content"] as? [[String: Any]], !content.isEmpty {
            var parts: [String] = []
            for block in content {
                let type = (block["type"] as? String) ?? "text"
                switch type {
                case "thinking":
                    if let thinking = block["thinking"] as? String, !thinking.isEmpty {
                        parts.append("<!-- thinking -->\n\(thinking)")
                    }
                case "text":
                    if let text = block["text"] as? String, !text.isEmpty {
                        parts.append(text)
                    }
                default:
                    if let text = block["text"] as? String, !text.isEmpty {
                        parts.append(text)
                    } else if let thinking = block["thinking"] as? String, !thinking.isEmpty {
                        parts.append(thinking)
                    }
                }
            }
            if !parts.isEmpty { return parts.joined(separator: "\n\n") }
        }
        return (rawMessage["text"] as? String) ?? ""
    }

    private static func date(from value: Any?) -> Date? {
        if let d = value as? Double { return Date(timeIntervalSince1970: d) }
        if let i = value as? Int { return Date(timeIntervalSince1970: Double(i)) }
        if let s = value as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: s)
        }
        return nil
    }

    private static func makeID<T: ThreadVaultID>(_ type: T.Type, _ external: String, prefix: String) -> T {
        if let uuid = UUID(uuidString: external) {
            return T(rawValue: uuid)
        }
        let hash = ContentHasher.hash("\(prefix).\(external)").rawValue
        let hex = String(hash.prefix(32))
        let chars = Array(hex)
        func slice(_ r: Range<Int>) -> String { String(chars[r]) }
        let formatted =
            "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return T(rawValue: UUID(uuidString: formatted) ?? UUID())
    }
}
