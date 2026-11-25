import AdapterCore
import Foundation
import ThreadVaultDomain

/// Mutable buffers while a live continue stream is running.
public struct ContinueStreamState: Sendable {
    public var messages: [Message]
    public var nextSequence: Int
    public var assistantMessageID: MessageID?
    public var thinkingMessageID: MessageID?
    public var status: String?
    public var didFinish: Bool
    public var errorDescription: String?

    public init(
        messages: [Message],
        nextSequence: Int,
        assistantMessageID: MessageID? = nil,
        thinkingMessageID: MessageID? = nil,
        status: String? = nil,
        didFinish: Bool = false,
        errorDescription: String? = nil
    ) {
        self.messages = messages
        self.nextSequence = nextSequence
        self.assistantMessageID = assistantMessageID
        self.thinkingMessageID = thinkingMessageID
        self.status = status
        self.didFinish = didFinish
        self.errorDescription = errorDescription
    }
}

/// Pure reducer for `LiveConversationEvent` → in-memory timeline updates.
public enum ContinueStreamReducer: Sendable {
    public static func apply(_ event: LiveConversationEvent, to state: inout ContinueStreamState) {
        switch event {
        case .textDelta(let delta):
            upsertAssistant(appending: delta, replacing: false, rawJSON: nil, in: &state)

        case .thinkingDelta(let delta):
            upsertThinking(appending: delta, in: &state)

        case .messageCompleted(let role, let content, let rawJSON):
            switch role {
            case .assistant:
                upsertAssistant(appending: content, replacing: true, rawJSON: rawJSON, in: &state)
            case .thinking:
                replaceThinking(content, in: &state)
            case .tool:
                appendStandalone(
                    role: .tool,
                    text: content,
                    rawJSON: rawJSON,
                    in: &state
                )
            case .user, .system, .unknown:
                appendStandalone(role: role, text: content, rawJSON: rawJSON, in: &state)
            }

        case .toolCallStarted(let name, let argumentsJSON):
            let args = String(data: argumentsJSON, encoding: .utf8) ?? ""
            appendStandalone(
                role: .tool,
                text: "\(name)\n\(args)",
                rawJSON: argumentsJSON,
                in: &state
            )

        case .toolCallFinished(let name, let resultJSON, let exitCode):
            let result = resultJSON.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let code = exitCode.map(String.init) ?? "?"
            appendStandalone(
                role: .tool,
                text: "\(name) exit \(code)\n\(result)",
                rawJSON: resultJSON,
                in: &state
            )

        case .finished(let reason):
            state.didFinish = true
            state.status = reason.map { "Finished (\($0))" } ?? "Finished"

        case .stderr:
            // Never surface raw stderr content in the timeline; keep a generic status.
            state.status = "Provider reported a warning"
        }
    }

    private static func upsertAssistant(
        appending text: String,
        replacing: Bool,
        rawJSON: Data?,
        in state: inout ContinueStreamState
    ) {
        if let id = state.assistantMessageID,
           let index = state.messages.firstIndex(where: { $0.id == id })
        {
            var message = state.messages[index]
            message.contentMarkdown = replacing ? text : message.contentMarkdown + text
            message.contentHash = ContentHasher.hashMessage(
                role: .assistant,
                text: message.contentMarkdown,
                externalID: message.externalID
            )
            if let rawJSON {
                message.rawJSON = rawJSON
            }
            state.messages[index] = message
            return
        }

        let id = MessageID()
        state.assistantMessageID = id
        let conversationID = state.messages.last?.conversationID
            ?? ConversationID()
        // Prefer conversation id from an earlier message when available.
        let cid = state.messages.first?.conversationID ?? conversationID
        let message = Message(
            id: id,
            conversationID: cid,
            role: .assistant,
            contentMarkdown: text,
            createdAt: Date(),
            sequenceNumber: state.nextSequence,
            contentHash: ContentHasher.hashMessage(role: .assistant, text: text, externalID: nil),
            rawJSON: rawJSON
        )
        state.nextSequence += 1
        state.messages.append(message)
    }

    private static func upsertThinking(appending text: String, in state: inout ContinueStreamState) {
        if let id = state.thinkingMessageID,
           let index = state.messages.firstIndex(where: { $0.id == id })
        {
            var message = state.messages[index]
            message.contentMarkdown += text
            message.contentHash = ContentHasher.hashMessage(
                role: .thinking,
                text: message.contentMarkdown,
                externalID: nil
            )
            state.messages[index] = message
            return
        }
        replaceThinking(text, in: &state)
    }

    private static func replaceThinking(_ text: String, in state: inout ContinueStreamState) {
        if let id = state.thinkingMessageID,
           let index = state.messages.firstIndex(where: { $0.id == id })
        {
            var message = state.messages[index]
            message.contentMarkdown = text
            message.contentHash = ContentHasher.hashMessage(
                role: .thinking,
                text: text,
                externalID: nil
            )
            state.messages[index] = message
            return
        }
        let id = MessageID()
        state.thinkingMessageID = id
        let cid = state.messages.first?.conversationID ?? ConversationID()
        let message = Message(
            id: id,
            conversationID: cid,
            role: .thinking,
            contentMarkdown: text,
            createdAt: Date(),
            sequenceNumber: state.nextSequence,
            contentHash: ContentHasher.hashMessage(role: .thinking, text: text, externalID: nil)
        )
        state.nextSequence += 1
        state.messages.append(message)
    }

    private static func appendStandalone(
        role: MessageRole,
        text: String,
        rawJSON: Data?,
        in state: inout ContinueStreamState
    ) {
        let cid = state.messages.first?.conversationID ?? ConversationID()
        let message = Message(
            conversationID: cid,
            role: role,
            contentMarkdown: text,
            createdAt: Date(),
            sequenceNumber: state.nextSequence,
            contentHash: ContentHasher.hashMessage(role: role, text: text, externalID: nil),
            rawJSON: rawJSON
        )
        state.nextSequence += 1
        state.messages.append(message)
    }
}
