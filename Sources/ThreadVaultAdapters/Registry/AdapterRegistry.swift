import AdapterCore
import AntigravityLegacyAdapter
import ChatGPTExportAdapter
import ClaudeCodeAdapter
import ClaudeExportAdapter
import CodexAdapter
import CursorLegacyAdapter
import Foundation
import GeminiCLIAdapter
import GeminiTakeoutAdapter
import KimiAdapter
import OllamaAdapter
import ThreadVaultDomain

/// Sole construction site for adapters. Adding a provider = one module + one registry line.
public struct AdapterRegistry: Sendable {
    public let adapters: [any ConversationAdapter]

    public init(adapters: [any ConversationAdapter]? = nil) {
        self.adapters = adapters ?? Self.defaultAdapters()
    }

    public func adapter(id: String) -> (any ConversationAdapter)? {
        adapters.first { $0.identifier == id }
    }

    public func adapters(with capability: AdapterCapabilities) -> [any ConversationAdapter] {
        adapters.filter { $0.capabilities.contains(capability) }
    }

    /// Maps stored `ProviderKind` → registry adapter used for capability gating in UI.
    public func adapter(for provider: ProviderKind) -> (any ConversationAdapter)? {
        let id: String?
        switch provider {
        case .chatgpt: id = "ChatGPTExport"
        case .claude: id = "ClaudeExport"
        case .claudeCode: id = "ClaudeCode"
        case .codex: id = "Codex"
        case .gemini: id = "GeminiTakeout"
        case .geminiCLI: id = "GeminiCLI"
        case .ollama: id = "Ollama"
        case .kimi: id = "Kimi"
        case .cursor: id = "CursorLegacy"
        case .antigravity: id = "AntigravityLegacy"
        case .unknown: id = nil
        }
        guard let id else { return nil }
        return adapter(id: id)
    }

    public func canContinue(provider: ProviderKind) -> Bool {
        adapter(for: provider)?.capabilities.contains(.continueConversation) ?? false
    }

    public func canOpenOriginal(provider: ProviderKind) -> Bool {
        adapter(for: provider)?.capabilities.contains(.openOriginal) ?? false
    }

    /// Local filesystem session importers (bulk + liveWatch) — excludes export-folder adapters.
    public var localSessionAdapters: [any ConversationAdapter] {
        adapters.filter {
            $0.capabilities.isSuperset(of: [.bulkImport, .liveWatch])
        }
    }

    /// Official export archives that need a user-picked folder (bulkImport without liveWatch).
    public var exportArchiveAdapters: [any ConversationAdapter] {
        adapters.filter {
            $0.capabilities.contains(.bulkImport) && !$0.capabilities.contains(.liveWatch)
        }
    }

    public func isExportArchiveAdapter(id: String) -> Bool {
        exportArchiveAdapters.contains { $0.identifier == id }
    }

    /// Fresh export adapter instance pointed at `searchRoots` (registry defaults use empty roots).
    public func exportAdapter(id: String, searchRoots: [URL]) -> (any ConversationAdapter)? {
        switch id {
        case "ChatGPTExport":
            return ChatGPTExportSource(searchRoots: searchRoots)
        case "ClaudeExport":
            return ClaudeExportSource(searchRoots: searchRoots)
        case "GeminiTakeout":
            return GeminiTakeoutSource(searchRoots: searchRoots)
        case "KimiExport":
            return KimiExportSource(searchRoots: searchRoots)
        default:
            return nil
        }
    }

    /// Union of watched roots across adapters that declare `.liveWatch`.
    public var watchedPathPrefixes: [URL] {
        adapters
            .filter { $0.capabilities.contains(.liveWatch) }
            .flatMap(\.watchedPathPrefixes)
    }

    public static func defaultAdapters() -> [any ConversationAdapter] {
        [
            ChatGPTExportSource(),
            ClaudeExportSource(),
            GeminiTakeoutSource(),
            KimiExportSource(),
            CodexSource(),
            ClaudeCodeSource(),
            GeminiCLISource(),
            OllamaSource(),
            KimiSource(),
            CursorLegacySource(),
            AntigravityLegacySource(),
        ]
    }
}
