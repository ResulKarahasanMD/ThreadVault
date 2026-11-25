import Foundation
import ThreadVaultDomain
import ThreadVaultStorage

/// Built-in sidebar smart collections.
public enum SmartCollection: String, Hashable, CaseIterable, Sendable {
    case continueable
    case exports
    case localSessions
    case largeThreads

    public var title: String {
        switch self {
        case .continueable: "Continueable"
        case .exports: "Exports"
        case .localSessions: "Local Sessions"
        case .largeThreads: "Large Threads"
        }
    }

    public var systemImage: String {
        switch self {
        case .continueable: "arrow.triangle.2.circlepath"
        case .exports: "square.and.arrow.down"
        case .localSessions: "internaldrive"
        case .largeThreads: "text.badge.plus"
        }
    }

    public var detail: String {
        switch self {
        case .continueable: "Adapters that support in-app continue"
        case .exports: "Imported from official export archives"
        case .localSessions: "Imported from local CLI/IDE session files"
        case .largeThreads: "10+ messages"
        }
    }
}

/// User-saved bookmark of a sidebar filter.
public struct SavedFilter: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var payload: String
    public var createdAt: Date

    public init(id: String, name: String, kind: String, payload: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt
    }

    public init(record: SavedFilterRecord) {
        self.init(
            id: record.id,
            name: record.name,
            kind: record.kind,
            payload: record.payload,
            createdAt: record.createdAt
        )
    }

    public var sidebarItem: SidebarItem? {
        switch kind {
        case "smartCollection":
            guard let collection = SmartCollection(rawValue: payload) else { return nil }
            return .smartCollection(collection)
        case "provider":
            return .provider(ProviderKind(rawProvider: payload))
        case "project":
            return .project(payload)
        case "starred":
            return .starred
        case "newImports":
            return .newImports
        default:
            return nil
        }
    }

    public static func bookmark(from item: SidebarItem, name: String) -> SavedFilter? {
        switch item {
        case .smartCollection(let collection):
            return SavedFilter(
                id: UUID().uuidString,
                name: name,
                kind: "smartCollection",
                payload: collection.rawValue
            )
        case .provider(let provider):
            return SavedFilter(
                id: UUID().uuidString,
                name: name,
                kind: "provider",
                payload: provider.description
            )
        case .project(let path):
            return SavedFilter(
                id: UUID().uuidString,
                name: name,
                kind: "project",
                payload: path
            )
        case .starred:
            return SavedFilter(id: UUID().uuidString, name: name, kind: "starred", payload: "")
        case .newImports:
            return SavedFilter(id: UUID().uuidString, name: name, kind: "newImports", payload: "")
        case .all, .quarantine, .savedFilter:
            return nil
        }
    }
}

/// Sidebar destinations for the three-column shell.
public enum SidebarItem: Hashable, Sendable {
    case all
    case newImports
    case starred
    case provider(ProviderKind)
    /// Absolute workspace path, or empty string for conversations without a workspace.
    case project(String)
    case smartCollection(SmartCollection)
    case savedFilter(String)
    case quarantine

    public var title: String {
        switch self {
        case .all: "All"
        case .newImports: "New Imports"
        case .starred: "Starred"
        case .provider(let provider): Self.displayName(for: provider)
        case .project(let path): Self.projectDisplayName(path)
        case .smartCollection(let collection): collection.title
        case .savedFilter: "Saved"
        case .quarantine: "Quarantine"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .newImports: "sparkles"
        case .starred: "star"
        case .provider: "bubble.left.and.bubble.right"
        case .project: "folder"
        case .smartCollection(let collection): collection.systemImage
        case .savedFilter: "bookmark"
        case .quarantine: "exclamationmark.triangle"
        }
    }

    public var canBookmark: Bool {
        switch self {
        case .smartCollection, .provider, .project, .starred, .newImports:
            return true
        case .all, .quarantine, .savedFilter:
            return false
        }
    }

    public static func displayName(for provider: ProviderKind) -> String {
        switch provider {
        case .chatgpt: "ChatGPT"
        case .claude: "Claude"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .geminiCLI: "Gemini CLI"
        case .ollama: "Ollama"
        case .kimi: "Kimi"
        case .cursor: "Cursor"
        case .antigravity: "Antigravity"
        case .unknown(let value): value
        }
    }

    public static func projectKey(for workspacePath: String?) -> String {
        guard let workspacePath, !workspacePath.isEmpty else { return "" }
        return workspacePath
    }

    public static func projectDisplayName(_ path: String) -> String {
        if path.isEmpty { return "No Project" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Sidebar labels keyed by project path. Paths whose folder names collide get the
    /// shortest trailing part of their parent folder that tells them apart, e.g.
    /// "codex — example" and "codex — EXAMPLE-DRIVE".
    public static func projectDisplayNames(for paths: [String]) -> [String: String] {
        var labels: [String: String] = [:]
        let unique = Set(paths)
        if unique.contains("") { labels[""] = projectDisplayName("") }
        let groups = Dictionary(grouping: unique.filter { !$0.isEmpty }, by: projectDisplayName)
        for (name, group) in groups {
            guard group.count > 1 else {
                labels[group[0]] = name
                continue
            }
            let parents = group.map { path in
                (path, (path as NSString).deletingLastPathComponent.split(separator: "/").map(String.init))
            }
            // At full depth every suffix is the whole parent path, which differs because the paths do.
            let maxDepth = max(1, parents.map(\.1.count).max() ?? 1)
            for depth in 1...maxDepth {
                let suffixes = parents.map { ($0.0, parentSuffix($0.1, depth: depth)) }
                if Set(suffixes.map(\.1)).count == group.count || depth == maxDepth {
                    for (path, suffix) in suffixes { labels[path] = "\(name) — \(suffix)" }
                    break
                }
            }
        }
        return labels
    }

    private static func parentSuffix(_ components: [String], depth: Int) -> String {
        if depth > components.count { return "/" + components.joined(separator: "/") }
        return components.suffix(depth).joined(separator: "/")
    }
}
