import Foundation

/// Points back to an exact origin in a provider export, local session file, or live session.
public struct SourceLocator: Hashable, Sendable, Codable {
    public var provider: ProviderKind
    public var externalConversationID: String?
    public var externalMessageID: String?
    public var localFilePath: String?
    public var workspacePath: String?
    public var originalURL: URL?
    public var sessionID: String?

    public init(
        provider: ProviderKind,
        externalConversationID: String? = nil,
        externalMessageID: String? = nil,
        localFilePath: String? = nil,
        workspacePath: String? = nil,
        originalURL: URL? = nil,
        sessionID: String? = nil
    ) {
        self.provider = provider
        self.externalConversationID = externalConversationID
        self.externalMessageID = externalMessageID
        self.localFilePath = localFilePath
        self.workspacePath = workspacePath
        self.originalURL = originalURL
        self.sessionID = sessionID
    }
}

public struct ProviderAccount: Hashable, Sendable, Codable {
    public var id: ProviderAccountID
    public var provider: ProviderKind
    public var displayName: String
    public var accountHint: String?
    public var authenticationOwner: AuthOwner
    public var adapterIdentifier: String
    public var isEnabled: Bool
    public var lastSuccessfulImport: Date?

    public init(
        id: ProviderAccountID = ProviderAccountID(),
        provider: ProviderKind,
        displayName: String,
        accountHint: String? = nil,
        authenticationOwner: AuthOwner = .none,
        adapterIdentifier: String,
        isEnabled: Bool = true,
        lastSuccessfulImport: Date? = nil
    ) {
        self.id = id
        self.provider = provider
        self.displayName = displayName
        self.accountHint = accountHint
        self.authenticationOwner = authenticationOwner
        self.adapterIdentifier = adapterIdentifier
        self.isEnabled = isEnabled
        self.lastSuccessfulImport = lastSuccessfulImport
    }
}

public struct Conversation: Hashable, Sendable, Codable {
    public var id: ConversationID
    public var provider: ProviderKind
    public var externalID: String?
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var model: String?
    public var projectID: ProjectID?
    public var workspacePath: String?
    public var repositoryURL: URL?
    public var branchName: String?
    public var sourceLocator: SourceLocator
    public var importMethod: ImportMethod
    public var isArchivedAtSource: Bool
    public var rawContentHash: ContentHash

    public init(
        id: ConversationID = ConversationID(),
        provider: ProviderKind,
        externalID: String? = nil,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        model: String? = nil,
        projectID: ProjectID? = nil,
        workspacePath: String? = nil,
        repositoryURL: URL? = nil,
        branchName: String? = nil,
        sourceLocator: SourceLocator,
        importMethod: ImportMethod,
        isArchivedAtSource: Bool = false,
        rawContentHash: ContentHash
    ) {
        self.id = id
        self.provider = provider
        self.externalID = externalID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.model = model
        self.projectID = projectID
        self.workspacePath = workspacePath
        self.repositoryURL = repositoryURL
        self.branchName = branchName
        self.sourceLocator = sourceLocator
        self.importMethod = importMethod
        self.isArchivedAtSource = isArchivedAtSource
        self.rawContentHash = rawContentHash
    }
}

public struct Message: Hashable, Sendable, Codable {
    public var id: MessageID
    public var conversationID: ConversationID
    public var externalID: String?
    /// Branching: edited-message forks keep distinct parents.
    public var parentMessageID: MessageID?
    public var role: MessageRole
    public var contentMarkdown: String
    public var createdAt: Date
    public var model: String?
    public var sequenceNumber: Int
    public var tokenUsage: TokenUsage?
    public var finishReason: String?
    /// SHA-256 over canonical(role|text|externalID).
    public var contentHash: ContentHash
    /// ALWAYS retained so a future adapter version can re-parse without the original file.
    public var rawJSON: Data?

    public init(
        id: MessageID = MessageID(),
        conversationID: ConversationID,
        externalID: String? = nil,
        parentMessageID: MessageID? = nil,
        role: MessageRole,
        contentMarkdown: String,
        createdAt: Date,
        model: String? = nil,
        sequenceNumber: Int,
        tokenUsage: TokenUsage? = nil,
        finishReason: String? = nil,
        contentHash: ContentHash,
        rawJSON: Data? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.externalID = externalID
        self.parentMessageID = parentMessageID
        self.role = role
        self.contentMarkdown = contentMarkdown
        self.createdAt = createdAt
        self.model = model
        self.sequenceNumber = sequenceNumber
        self.tokenUsage = tokenUsage
        self.finishReason = finishReason
        self.contentHash = contentHash
        self.rawJSON = rawJSON
    }
}

public struct ToolCall: Hashable, Sendable, Codable {
    public var id: ToolCallID
    public var messageID: MessageID
    public var toolName: String
    public var argumentsJSON: Data
    public var resultJSON: Data?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var exitCode: Int?

    public init(
        id: ToolCallID = ToolCallID(),
        messageID: MessageID,
        toolName: String,
        argumentsJSON: Data,
        resultJSON: Data? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        exitCode: Int? = nil
    ) {
        self.id = id
        self.messageID = messageID
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.resultJSON = resultJSON
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
    }
}

public struct Attachment: Hashable, Sendable, Codable {
    public var id: AttachmentID
    public var conversationID: ConversationID
    public var messageID: MessageID
    public var filename: String
    public var mimeType: String
    public var size: Int64
    public var contentHash: ContentHash
    public var localObjectPath: String
    public var originalSource: String

    public init(
        id: AttachmentID = AttachmentID(),
        conversationID: ConversationID,
        messageID: MessageID,
        filename: String,
        mimeType: String,
        size: Int64,
        contentHash: ContentHash,
        localObjectPath: String,
        originalSource: String
    ) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.contentHash = contentHash
        self.localObjectPath = localObjectPath
        self.originalSource = originalSource
    }
}

public struct CodeArtifact: Hashable, Sendable, Codable {
    public var id: CodeArtifactID
    public var conversationID: ConversationID
    public var messageID: MessageID
    public var repositoryPath: String?
    public var filePath: String
    public var operation: CodeArtifactOperation
    public var beforeHash: ContentHash?
    public var afterHash: ContentHash?
    public var unifiedDiff: String?

    public init(
        id: CodeArtifactID = CodeArtifactID(),
        conversationID: ConversationID,
        messageID: MessageID,
        repositoryPath: String? = nil,
        filePath: String,
        operation: CodeArtifactOperation,
        beforeHash: ContentHash? = nil,
        afterHash: ContentHash? = nil,
        unifiedDiff: String? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.messageID = messageID
        self.repositoryPath = repositoryPath
        self.filePath = filePath
        self.operation = operation
        self.beforeHash = beforeHash
        self.afterHash = afterHash
        self.unifiedDiff = unifiedDiff
    }
}
