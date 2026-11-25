import Foundation

/// Known providers plus an escape hatch for anything we haven't modeled yet.
public enum ProviderKind: Hashable, Sendable, Codable, CustomStringConvertible {
    case chatgpt
    case claude
    case claudeCode
    case codex
    case gemini
    case geminiCLI
    case ollama
    case kimi
    case cursor
    case antigravity
    case unknown(String)

    public var description: String {
        switch self {
        case .chatgpt: "chatgpt"
        case .claude: "claude"
        case .claudeCode: "claudeCode"
        case .codex: "codex"
        case .gemini: "gemini"
        case .geminiCLI: "geminiCLI"
        case .ollama: "ollama"
        case .kimi: "kimi"
        case .cursor: "cursor"
        case .antigravity: "antigravity"
        case .unknown(let value): value
        }
    }

    public init(rawProvider: String) {
        switch rawProvider.lowercased() {
        case "chatgpt", "openai": self = .chatgpt
        case "claude", "claude.ai", "claudeexport": self = .claude
        case "claudecode", "claude-code", "claude_code": self = .claudeCode
        case "codex": self = .codex
        case "gemini", "geminitakeout": self = .gemini
        case "geminicli", "gemini-cli", "gemini_cli": self = .geminiCLI
        case "ollama": self = .ollama
        case "kimi": self = .kimi
        case "cursor": self = .cursor
        case "antigravity": self = .antigravity
        default: self = .unknown(rawProvider)
        }
    }
}

/// Auth is always owned by an official client — ThreadVault never stores credentials.
public enum AuthOwner: Hashable, Sendable, Codable {
    case officialApp(String)
    case officialCLI(path: String)
    case none
}

public enum ImportMethod: String, Hashable, Sendable, Codable {
    case exportArchive
    case localSession
    case liveCLI
    case liveHTTP
    case manual
}

public enum MessageRole: Hashable, Sendable, Codable, CustomStringConvertible {
    case user
    case assistant
    case system
    case tool
    case thinking
    case unknown(String)

    public var description: String {
        switch self {
        case .user: "user"
        case .assistant: "assistant"
        case .system: "system"
        case .tool: "tool"
        case .thinking: "thinking"
        case .unknown(let value): value
        }
    }

    public init(rawRole: String) {
        switch rawRole.lowercased() {
        case "user", "human": self = .user
        case "assistant", "model", "ai": self = .assistant
        case "system": self = .system
        case "tool", "function": self = .tool
        case "thinking", "thought", "reasoning": self = .thinking
        default: self = .unknown(rawRole)
        }
    }
}

public enum CodeArtifactOperation: Hashable, Sendable, Codable {
    case create
    case modify
    case delete
    case rename
    case unknown(String)

    public init(rawOperation: String) {
        switch rawOperation.lowercased() {
        case "create", "add", "write": self = .create
        case "modify", "edit", "update", "patch": self = .modify
        case "delete", "remove", "unlink": self = .delete
        case "rename", "move": self = .rename
        default: self = .unknown(rawOperation)
        }
    }
}

public struct TokenUsage: Hashable, Sendable, Codable {
    public var promptTokens: Int?
    public var completionTokens: Int?
    public var totalTokens: Int?

    public init(promptTokens: Int? = nil, completionTokens: Int? = nil, totalTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }
}
