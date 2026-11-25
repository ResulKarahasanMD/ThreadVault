import Foundation
import ThreadVaultDomain

public enum DomainRecordMapper {
    public static func conversationRecord(from conversation: Conversation) -> ConversationRecord {
        ConversationRecord(
            id: conversation.id.rawValue.uuidString,
            provider: conversation.provider.description,
            externalID: conversation.externalID,
            title: conversation.title,
            createdAt: conversation.createdAt,
            updatedAt: conversation.updatedAt,
            model: conversation.model,
            projectID: conversation.projectID?.rawValue.uuidString,
            workspacePath: conversation.workspacePath,
            repositoryURL: conversation.repositoryURL?.absoluteString,
            branchName: conversation.branchName,
            sourceExternalConversationID: conversation.sourceLocator.externalConversationID,
            sourceExternalMessageID: conversation.sourceLocator.externalMessageID,
            sourceLocalFilePath: conversation.sourceLocator.localFilePath,
            sourceWorkspacePath: conversation.sourceLocator.workspacePath,
            sourceOriginalURL: conversation.sourceLocator.originalURL?.absoluteString,
            sourceSessionID: conversation.sourceLocator.sessionID,
            importMethod: conversation.importMethod.rawValue,
            isArchivedAtSource: conversation.isArchivedAtSource,
            rawContentHash: conversation.rawContentHash.rawValue
        )
    }

    public static func messageRecord(
        from message: Message,
        provider: String,
        externalConversationID: String?,
        conversationTitle: String
    ) -> MessageRecord {
        MessageRecord(
            id: message.id.rawValue.uuidString,
            conversationID: message.conversationID.rawValue.uuidString,
            provider: provider,
            externalConversationID: externalConversationID,
            externalID: message.externalID,
            parentMessageID: message.parentMessageID?.rawValue.uuidString,
            role: message.role.description,
            contentMarkdown: message.contentMarkdown,
            conversationTitle: conversationTitle,
            createdAt: message.createdAt,
            model: message.model,
            sequenceNumber: message.sequenceNumber,
            tokenPrompt: message.tokenUsage?.promptTokens,
            tokenCompletion: message.tokenUsage?.completionTokens,
            tokenTotal: message.tokenUsage?.totalTokens,
            finishReason: message.finishReason,
            contentHash: message.contentHash.rawValue,
            rawJSON: message.rawJSON
        )
    }

    public static func toolCallRecord(from toolCall: ToolCall) -> ToolCallRecord {
        ToolCallRecord(
            id: toolCall.id.rawValue.uuidString,
            messageID: toolCall.messageID.rawValue.uuidString,
            toolName: toolCall.toolName,
            argumentsJSON: toolCall.argumentsJSON,
            resultJSON: toolCall.resultJSON,
            startedAt: toolCall.startedAt,
            finishedAt: toolCall.finishedAt,
            exitCode: toolCall.exitCode
        )
    }

    public static func attachmentRecord(from attachment: Attachment) -> AttachmentRecord {
        AttachmentRecord(
            id: attachment.id.rawValue.uuidString,
            conversationID: attachment.conversationID.rawValue.uuidString,
            messageID: attachment.messageID.rawValue.uuidString,
            filename: attachment.filename,
            mimeType: attachment.mimeType,
            size: attachment.size,
            contentHash: attachment.contentHash.rawValue,
            localObjectPath: attachment.localObjectPath,
            originalSource: attachment.originalSource
        )
    }

    public static func codeArtifactRecord(from artifact: CodeArtifact) -> CodeArtifactRecord {
        let operation: String = switch artifact.operation {
        case .create: "create"
        case .modify: "modify"
        case .delete: "delete"
        case .rename: "rename"
        case .unknown(let value): value
        }
        return CodeArtifactRecord(
            id: artifact.id.rawValue.uuidString,
            conversationID: artifact.conversationID.rawValue.uuidString,
            messageID: artifact.messageID.rawValue.uuidString,
            repositoryPath: artifact.repositoryPath,
            filePath: artifact.filePath,
            operation: operation,
            beforeHash: artifact.beforeHash?.rawValue,
            afterHash: artifact.afterHash?.rawValue,
            unifiedDiff: artifact.unifiedDiff
        )
    }

    public static func conversation(from record: ConversationRecord) throws -> Conversation {
        guard let id = UUID(uuidString: record.id) else {
            throw StorageError.invalidIdentifier(record.id)
        }
        let projectID: ProjectID? = try record.projectID.map { raw in
            guard let uuid = UUID(uuidString: raw) else {
                throw StorageError.invalidIdentifier(raw)
            }
            return ProjectID(rawValue: uuid)
        }
        guard let importMethod = ImportMethod(rawValue: record.importMethod) else {
            throw StorageError.invalidIdentifier(record.importMethod)
        }
        let provider = ProviderKind(rawProvider: record.provider)
        return Conversation(
            id: ConversationID(rawValue: id),
            provider: provider,
            externalID: record.externalID,
            title: record.title,
            createdAt: record.createdAt,
            updatedAt: record.updatedAt,
            model: record.model,
            projectID: projectID,
            workspacePath: record.workspacePath,
            repositoryURL: record.repositoryURL.flatMap(URL.init(string:)),
            branchName: record.branchName,
            sourceLocator: SourceLocator(
                provider: provider,
                externalConversationID: record.sourceExternalConversationID,
                externalMessageID: record.sourceExternalMessageID,
                localFilePath: record.sourceLocalFilePath,
                workspacePath: record.sourceWorkspacePath,
                originalURL: record.sourceOriginalURL.flatMap(URL.init(string:)),
                sessionID: record.sourceSessionID
            ),
            importMethod: importMethod,
            isArchivedAtSource: record.isArchivedAtSource,
            rawContentHash: ContentHash(record.rawContentHash)
        )
    }

    public static func message(from record: MessageRecord) throws -> Message {
        guard let id = UUID(uuidString: record.id) else {
            throw StorageError.invalidIdentifier(record.id)
        }
        guard let conversationID = UUID(uuidString: record.conversationID) else {
            throw StorageError.invalidIdentifier(record.conversationID)
        }
        let parentMessageID: MessageID? = try record.parentMessageID.map { raw in
            guard let uuid = UUID(uuidString: raw) else {
                throw StorageError.invalidIdentifier(raw)
            }
            return MessageID(rawValue: uuid)
        }
        let tokenUsage: TokenUsage?
        if record.tokenPrompt != nil || record.tokenCompletion != nil || record.tokenTotal != nil {
            tokenUsage = TokenUsage(
                promptTokens: record.tokenPrompt,
                completionTokens: record.tokenCompletion,
                totalTokens: record.tokenTotal
            )
        } else {
            tokenUsage = nil
        }
        return Message(
            id: MessageID(rawValue: id),
            conversationID: ConversationID(rawValue: conversationID),
            externalID: record.externalID,
            parentMessageID: parentMessageID,
            role: MessageRole(rawRole: record.role),
            contentMarkdown: record.contentMarkdown,
            createdAt: record.createdAt,
            model: record.model,
            sequenceNumber: record.sequenceNumber,
            tokenUsage: tokenUsage,
            finishReason: record.finishReason,
            contentHash: ContentHash(record.contentHash),
            rawJSON: record.rawJSON
        )
    }

    public static func toolCall(from record: ToolCallRecord) throws -> ToolCall {
        guard let id = UUID(uuidString: record.id) else {
            throw StorageError.invalidIdentifier(record.id)
        }
        guard let messageID = UUID(uuidString: record.messageID) else {
            throw StorageError.invalidIdentifier(record.messageID)
        }
        return ToolCall(
            id: ToolCallID(rawValue: id),
            messageID: MessageID(rawValue: messageID),
            toolName: record.toolName,
            argumentsJSON: record.argumentsJSON,
            resultJSON: record.resultJSON,
            startedAt: record.startedAt,
            finishedAt: record.finishedAt,
            exitCode: record.exitCode
        )
    }

    public static func attachment(from record: AttachmentRecord) throws -> Attachment {
        guard let id = UUID(uuidString: record.id) else {
            throw StorageError.invalidIdentifier(record.id)
        }
        guard let conversationID = UUID(uuidString: record.conversationID) else {
            throw StorageError.invalidIdentifier(record.conversationID)
        }
        guard let messageID = UUID(uuidString: record.messageID) else {
            throw StorageError.invalidIdentifier(record.messageID)
        }
        return Attachment(
            id: AttachmentID(rawValue: id),
            conversationID: ConversationID(rawValue: conversationID),
            messageID: MessageID(rawValue: messageID),
            filename: record.filename,
            mimeType: record.mimeType,
            size: record.size,
            contentHash: ContentHash(record.contentHash),
            localObjectPath: record.localObjectPath,
            originalSource: record.originalSource
        )
    }

    public static func codeArtifact(from record: CodeArtifactRecord) throws -> CodeArtifact {
        guard let id = UUID(uuidString: record.id) else {
            throw StorageError.invalidIdentifier(record.id)
        }
        guard let conversationID = UUID(uuidString: record.conversationID) else {
            throw StorageError.invalidIdentifier(record.conversationID)
        }
        guard let messageID = UUID(uuidString: record.messageID) else {
            throw StorageError.invalidIdentifier(record.messageID)
        }
        return CodeArtifact(
            id: CodeArtifactID(rawValue: id),
            conversationID: ConversationID(rawValue: conversationID),
            messageID: MessageID(rawValue: messageID),
            repositoryPath: record.repositoryPath,
            filePath: record.filePath,
            operation: CodeArtifactOperation(rawOperation: record.operation),
            beforeHash: record.beforeHash.map { ContentHash($0) },
            afterHash: record.afterHash.map { ContentHash($0) },
            unifiedDiff: record.unifiedDiff
        )
    }
}
