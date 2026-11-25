import Foundation
import ThreadVaultDomain
import AdapterCore

public enum ChatGPTExportParser {
    public static func parseConversationsJSON(
        data: Data,
        sourceFile: String,
        adapterID: String
    ) -> (events: [NormalizedEvent], quarantined: Int) {
        var events: [NormalizedEvent] = []
        var quarantined = 0

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        sourceLineNumber: nil,
                        sourceOffset: 0,
                        errorDescription: "conversations.json is not valid JSON",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        let conversations: [[String: Any]]
        if let array = root as? [[String: Any]] {
            conversations = array
        } else if let single = root as? [String: Any] {
            conversations = [single]
        } else {
            events.append(
                .quarantine(
                    QuarantineEvent(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        errorDescription: "top-level JSON must be an array or object",
                        rawBytes: data
                    )
                )
            )
            return (events, 1)
        }

        events.append(.progress(ImportProgress(discovered: conversations.count)))

        for (index, rawConversation) in conversations.enumerated() {
            do {
                let parsed = try parseConversation(
                    rawConversation,
                    sourceFile: sourceFile,
                    conversationIndex: index
                )
                events.append(.conversation(parsed.conversation))
                for message in parsed.messages {
                    events.append(.message(message))
                }
            } catch {
                let rawBytes = (try? JSONSerialization.data(withJSONObject: rawConversation)) ?? Data()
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

    private struct ParsedConversation {
        var conversation: Conversation
        var messages: [Message]
    }

    private enum ParseError: Error {
        case missingMapping
        case missingID
    }

    private static func parseConversation(
        _ raw: [String: Any],
        sourceFile: String,
        conversationIndex: Int
    ) throws -> ParsedConversation {
        guard let mapping = raw["mapping"] as? [String: Any] else {
            throw ParseError.missingMapping
        }

        let externalID = (raw["id"] as? String)
            ?? (raw["conversation_id"] as? String)
            ?? "chatgpt-\(conversationIndex)"
        let title = (raw["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : "Untitled ChatGPT conversation"
        let createdAt = date(from: raw["create_time"]) ?? Date(timeIntervalSince1970: 0)
        let updatedAt = date(from: raw["update_time"]) ?? createdAt
        let currentNode = raw["current_node"] as? String

        let conversationID = makeConversationID(externalID)
        let locator = SourceLocator(
            provider: .chatgpt,
            externalConversationID: externalID,
            localFilePath: sourceFile,
            originalURL: URL(string: "https://chatgpt.com/c/\(externalID)"),
            sessionID: currentNode
        )

        let rawHash = ContentHasher.hash(
            (try? JSONSerialization.data(withJSONObject: raw)) ?? Data(externalID.utf8)
        )

        let conversation = Conversation(
            id: conversationID,
            provider: .chatgpt,
            externalID: externalID,
            title: resolvedTitle,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceLocator: locator,
            importMethod: .exportArchive,
            rawContentHash: rawHash
        )

        // Typed mapping nodes
        var nodes: [String: MappingNode] = [:]
        for (nodeID, value) in mapping {
            guard let object = value as? [String: Any] else { continue }
            nodes[nodeID] = MappingNode(id: nodeID, object: object)
        }

        // Stable MessageID per node that has a message
        var messageIDs: [String: MessageID] = [:]
        for (nodeID, node) in nodes where node.messageObject != nil {
            let externalMessageID = node.messageIDString ?? nodeID
            messageIDs[nodeID] = makeMessageID(externalMessageID)
        }

        var messages: [Message] = []
        // Deterministic order: by create_time then node id
        let ordered = nodes.values.sorted { lhs, rhs in
            let lt = lhs.createTime ?? 0
            let rt = rhs.createTime ?? 0
            if lt != rt { return lt < rt }
            return lhs.id < rhs.id
        }

        var sequence = 0
        for node in ordered {
            guard let messageObject = node.messageObject else { continue }
            guard let messageID = messageIDs[node.id] else { continue }

            let role = role(from: messageObject)
            let contentMarkdown = markdown(from: messageObject["content"])
            let externalMessageID = node.messageIDString ?? node.id
            let parentID = parentMessageID(of: node.id, nodes: nodes, messageIDs: messageIDs)
            let created = date(from: messageObject["create_time"]) ?? createdAt
            let model = ((messageObject["metadata"] as? [String: Any])?["model_slug"] as? String)

            let rawJSON = (try? JSONSerialization.data(withJSONObject: node.object)) ?? Data()

            let message = Message(
                id: messageID,
                conversationID: conversationID,
                externalID: externalMessageID,
                parentMessageID: parentID,
                role: role,
                contentMarkdown: contentMarkdown,
                createdAt: created,
                model: model,
                sequenceNumber: sequence,
                contentHash: ContentHasher.hashMessage(
                    role: role,
                    text: contentMarkdown,
                    externalID: externalMessageID
                ),
                rawJSON: rawJSON
            )
            messages.append(message)
            sequence += 1
        }

        return ParsedConversation(conversation: conversation, messages: messages)
    }

    private struct MappingNode {
        let id: String
        let object: [String: Any]
        var parent: String? { object["parent"] as? String }
        var children: [String] { object["children"] as? [String] ?? [] }
        var messageObject: [String: Any]? { object["message"] as? [String: Any] }
        var messageIDString: String? { messageObject?["id"] as? String }
        var createTime: Double? {
            if let n = messageObject?["create_time"] as? Double { return n }
            if let n = messageObject?["create_time"] as? Int { return Double(n) }
            return nil
        }
    }

    private static func parentMessageID(
        of nodeID: String,
        nodes: [String: MappingNode],
        messageIDs: [String: MessageID]
    ) -> MessageID? {
        var current = nodes[nodeID]?.parent
        var guardCount = 0
        while let parentID = current, guardCount < 10_000 {
            guardCount += 1
            if let mid = messageIDs[parentID] {
                return mid
            }
            current = nodes[parentID]?.parent
        }
        return nil
    }

    private static func role(from messageObject: [String: Any]) -> MessageRole {
        let author = messageObject["author"] as? [String: Any]
        let raw = (author?["role"] as? String) ?? "unknown"
        let contentType = (messageObject["content"] as? [String: Any])?["content_type"] as? String
        if contentType == "thoughts" || contentType == "reasoning_recap" {
            return .thinking
        }
        return MessageRole(rawRole: raw)
    }

    private static func markdown(from contentValue: Any?) -> String {
        guard let content = contentValue as? [String: Any] else { return "" }
        let contentType = content["content_type"] as? String

        if let parts = content["parts"] as? [Any] {
            let pieces = parts.compactMap { part -> String? in
                if let string = part as? String {
                    return string
                }
                if let dict = part as? [String: Any] {
                    if let text = dict["text"] as? String { return text }
                    if let pointer = dict["asset_pointer"] as? String {
                        return "![](chatgpt-asset:\(pointer))"
                    }
                    if let type = dict["content_type"] as? String {
                        return "[\(type)]"
                    }
                }
                return nil
            }
            let joined = pieces.joined(separator: "\n\n")
            if contentType == "code", !joined.contains("```") {
                return "```\n\(joined)\n```"
            }
            return joined
        }

        if let text = content["text"] as? String {
            return text
        }
        return ""
    }

    private static func date(from value: Any?) -> Date? {
        if let d = value as? Double { return Date(timeIntervalSince1970: d) }
        if let i = value as? Int { return Date(timeIntervalSince1970: Double(i)) }
        if let n = value as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue) }
        return nil
    }

    private static func makeConversationID(_ externalID: String) -> ConversationID {
        if let uuid = UUID(uuidString: externalID) {
            return ConversationID(uuid)
        }
        return ConversationID(uuid(fromStable: "chatgpt.conversation.\(externalID)"))
    }

    private static func makeMessageID(_ externalID: String) -> MessageID {
        if let uuid = UUID(uuidString: externalID) {
            return MessageID(uuid)
        }
        return MessageID(uuid(fromStable: "chatgpt.message.\(externalID)"))
    }

    private static func uuid(fromStable string: String) -> UUID {
        let hash = ContentHasher.hash(string).rawValue
        let hex = String(hash.prefix(32))
        let chars = Array(hex)
        func slice(_ r: Range<Int>) -> String {
            String(chars[r])
        }
        let formatted = "\(slice(0..<8))-\(slice(8..<12))-\(slice(12..<16))-\(slice(16..<20))-\(slice(20..<32))"
        return UUID(uuidString: formatted) ?? UUID()
    }
}
