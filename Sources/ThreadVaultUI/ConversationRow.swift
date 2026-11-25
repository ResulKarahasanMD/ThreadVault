import Foundation
import ThreadVaultDomain

/// List-row projection over a stored conversation.
public struct ConversationRow: Identifiable, Hashable, Sendable {
    public var conversation: Conversation
    public var messageCount: Int
    public var canContinue: Bool
    public var canOpenOriginal: Bool
    public var toolCallCount: Int
    public var attachmentCount: Int
    public var codeArtifactCount: Int

    public var id: ConversationID { conversation.id }

    public init(
        conversation: Conversation,
        messageCount: Int,
        canContinue: Bool,
        canOpenOriginal: Bool = false,
        toolCallCount: Int = 0,
        attachmentCount: Int = 0,
        codeArtifactCount: Int = 0
    ) {
        self.conversation = conversation
        self.messageCount = messageCount
        self.canContinue = canContinue
        self.canOpenOriginal = canOpenOriginal
        self.toolCallCount = toolCallCount
        self.attachmentCount = attachmentCount
        self.codeArtifactCount = codeArtifactCount
    }
}
