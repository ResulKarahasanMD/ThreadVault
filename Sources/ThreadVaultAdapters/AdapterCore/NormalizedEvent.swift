import Foundation
import ThreadVaultDomain

/// Normalized units emitted by `importChanges`.
public enum NormalizedEvent: Sendable {
    case conversation(Conversation)
    case message(Message)
    case toolCall(ToolCall)
    case attachment(Attachment)
    case codeArtifact(CodeArtifact)
    case quarantine(QuarantineEvent)
    case checkpoint(ImportCheckpoint)
    case progress(ImportProgress)
}

/// Streaming events from a live CLI/HTTP continue session.
public enum LiveConversationEvent: Sendable, Equatable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallStarted(name: String, argumentsJSON: Data)
    case toolCallFinished(name: String, resultJSON: Data?, exitCode: Int?)
    case messageCompleted(role: MessageRole, contentMarkdown: String, rawJSON: Data?)
    case finished(reason: String?)
    case stderr(String)
}
