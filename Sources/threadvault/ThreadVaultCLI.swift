import AdapterCore
import ArgumentParser
import Foundation
import GRDB
import ThreadVaultAdapters
import ThreadVaultCrypto
import ThreadVaultDomain
import ThreadVaultImport
import ThreadVaultSearch
import ThreadVaultStorage

@main
struct ThreadVaultCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "threadvault",
        abstract: "Local-first AI conversation archive (macOS).",
        version: ThreadVaultDomain.packageVersion,
        subcommands: [
            Status.self,
            Doctor.self,
            List.self,
            Search.self,
            Quarantine.self,
            Export.self,
            Open.self,
            ImportCommand.self,
        ],
        defaultSubcommand: Status.self
    )
}

// MARK: - Shared options

struct LibraryOptions: ParsableArguments {
    @Option(name: .long, help: "Library root directory (default: ~/Library/Application Support/ThreadVault).")
    var root: String?

    @Flag(name: .long, help: "Use an ephemeral AES key (for disposable/test roots only).")
    var ephemeralCrypto: Bool = false

    func openDatabase() throws -> AppDatabase {
        let paths: AppSupportPaths
        if let root {
            let url = URL(fileURLWithPath: root, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            paths = AppSupportPaths(rootDirectory: url)
        } else {
            paths = try AppSupportPaths.live()
        }
        let crypto: VaultCryptoBox = ephemeralCrypto ? .ephemeral() : try .keychainDefault()
        return try AppDatabase.open(paths: paths, crypto: crypto)
    }
}

// MARK: - status

struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show library path, conversation counts, and adapter capabilities."
    )

    @OptionGroup var library: LibraryOptions

    func run() async throws {
        let database = try library.openDatabase()
        let registry = AdapterRegistry()
        let counts = try await database.dbPool.read { db in
            try ConversationStore.countByProvider(db: db)
        }
        let total = counts.values.reduce(0, +)
        let quarantine = try await database.dbPool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM import_quarantine") ?? 0
        }

        print("threadvault \(ThreadVaultDomain.packageVersion)")
        print("library: \(database.paths.rootDirectory.path)")
        print("database: \(database.paths.databaseURL.path)")
        print("conversations: \(total)")
        if !counts.isEmpty {
            for key in counts.keys.sorted() {
                print("  \(key): \(counts[key]!)")
            }
        }
        print("quarantine: \(quarantine)")
        print("adapters:")
        for adapter in registry.adapters.sorted(by: {
            $0.identifier.localizedCaseInsensitiveCompare($1.identifier) == .orderedAscending
        }) {
            let caps = describeCapabilities(adapter.capabilities)
            let local = registry.localSessionAdapters.contains(where: { $0.identifier == adapter.identifier })
                ? " local-session"
                : ""
            print("  \(adapter.identifier)\(local) — \(caps)")
        }
    }
}

// MARK: - doctor

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Sanity-check the library and discover local session sources."
    )

    @OptionGroup var library: LibraryOptions

    func run() async throws {
        let database = try library.openDatabase()
        let registry = AdapterRegistry()
        print("threadvault \(ThreadVaultDomain.packageVersion)")
        print("library: \(database.paths.rootDirectory.path)")
        print("crypto: \(library.ephemeralCrypto ? "ephemeral" : "keychain")")

        for adapter in registry.localSessionAdapters.sorted(by: {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }) {
            do {
                let sources = try await adapter.discoverSources()
                print("\(adapter.identifier): \(sources.count) source(s)")
            } catch {
                print("\(adapter.identifier): discover failed (\(error.localizedDescription))")
            }
        }
        print("status: ok")
    }
}

// MARK: - list

struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List conversations in the library."
    )

    @OptionGroup var library: LibraryOptions

    @Option(name: .long, help: "Filter by provider kind (codex, claudeCode, kimi, …).")
    var provider: String?

    @Option(name: .long, help: "Maximum rows to print (default 50).")
    var limit: Int = 50

    func run() async throws {
        let database = try library.openDatabase()
        let crypto = database.crypto
        let records = try await database.dbPool.read { db -> [ConversationRecord] in
            if let provider {
                return try ConversationStore.fetch(provider: provider, db: db, crypto: crypto)
            }
            return try ConversationStore.fetchAll(db: db, crypto: crypto)
        }

        let slice = Array(records.prefix(max(0, limit)))
        if slice.isEmpty {
            print("No conversations.")
            return
        }

        let formatter = ISO8601DateFormatter()
        for record in slice {
            let updated = formatter.string(from: record.updatedAt)
            let title = record.title.replacingOccurrences(of: "\n", with: " ")
            let clipped = title.count > 72 ? String(title.prefix(72)) + "…" : title
            print("\(record.provider)\t\(updated)\t\(clipped)\t\(record.id)")
        }
        if records.count > slice.count {
            print("… \(records.count - slice.count) more (raise --limit)")
        }
    }
}

// MARK: - search

struct Search: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Full-text search message bodies and titles (plaintext FTS index)."
    )

    @OptionGroup var library: LibraryOptions

    @Argument(help: "Search query (tokens ANDed).")
    var query: String

    @Option(name: .long, help: "Maximum hits (default 20).")
    var limit: Int = 20

    func run() async throws {
        let database = try library.openDatabase()
        let hits = try await database.dbPool.read { db in
            try ThreadVaultSearch.search(query: query, db: db, limit: limit)
        }
        if hits.isEmpty {
            print("No matches.")
            return
        }
        for hit in hits {
            let title = hit.title.replacingOccurrences(of: "\n", with: " ")
            let clipped = title.count > 48 ? String(title.prefix(48)) + "…" : title
            print("\(hit.provider)\t\(clipped)\t\(hit.snippet)\t\(hit.conversationID)")
        }
    }
}

// MARK: - quarantine

struct Quarantine: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List or dismiss quarantined import rows (metadata only; raw preview optional)."
    )

    @OptionGroup var library: LibraryOptions

    @Option(name: .long, help: "Maximum rows to print (default 50).")
    var limit: Int = 50

    @Flag(name: .long, help: "Include a truncated raw-byte preview (local terminal only).")
    var showRaw: Bool = false

    @Option(name: .long, help: "Dismiss (delete) a quarantine row by id.")
    var dismiss: String?

    func run() async throws {
        let database = try library.openDatabase()
        if let dismiss {
            try await database.dbPool.write { db in
                try QuarantineStore.delete(id: dismiss, db: db)
            }
            print("dismissed \(dismiss)")
            return
        }

        let rows = try await database.dbPool.read { db in
            try QuarantineStore.fetchAll(db: db, crypto: database.crypto)
        }
        if rows.isEmpty {
            print("No quarantine rows.")
            return
        }
        let slice = Array(rows.prefix(max(0, limit)))
        let formatter = ISO8601DateFormatter()
        for record in slice {
            let created = formatter.string(from: record.createdAt)
            let file = record.sourceFile ?? "-"
            let line = record.sourceLineNumber.map(String.init) ?? "-"
            let error = record.error.replacingOccurrences(of: "\n", with: " ")
            print("\(record.id)\t\(record.adapterID)\t\(created)\t\(file)\t\(line)\t\(error)")
            if showRaw {
                let preview = QuarantineStore.preview(of: record.rawBytes, limit: 240)
                    .replacingOccurrences(of: "\n", with: "\\n")
                print("  raw[\(record.rawBytes.count)]: \(preview)")
            }
        }
        if rows.count > slice.count {
            print("… \(rows.count - slice.count) more (raise --limit)")
        }
    }
}

// MARK: - export

struct Export: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Export conversation(s) as Markdown."
    )

    @OptionGroup var library: LibraryOptions

    @Option(name: .long, help: "Conversation id (UUID). Omit with --all to export every conversation.")
    var conversation: String?

    @Flag(name: .long, help: "Export all conversations into --out (directory).")
    var all: Bool = false

    @Option(name: .long, help: "Output .md file, or directory when using --all (default: stdout / ./threadvault-export).")
    var out: String?

    func run() async throws {
        let database = try library.openDatabase()
        let crypto = database.crypto

        if all {
            let destination: URL
            if let out {
                destination = URL(fileURLWithPath: out, isDirectory: true)
            } else {
                destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                    .appendingPathComponent("threadvault-export", isDirectory: true)
            }
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            let conversations = try await database.dbPool.read { db in
                try ConversationStore.fetchAll(db: db, crypto: crypto)
            }
            if conversations.isEmpty {
                print("No conversations.")
                return
            }
            var written = 0
            for record in conversations {
                let conversation = try DomainRecordMapper.conversation(from: record)
                let messages = try await database.dbPool.read { db in
                    try MessageStore.fetch(conversationID: record.id, db: db, crypto: crypto)
                        .map { try DomainRecordMapper.message(from: $0) }
                }
                let markdown = MarkdownExporter.render(conversation: conversation, messages: messages)
                let fileURL = destination.appendingPathComponent(
                    MarkdownExporter.suggestedFilename(for: conversation)
                )
                try Data(markdown.utf8).write(to: fileURL, options: .atomic)
                written += 1
            }
            print("wrote \(written) file(s) to \(destination.path)")
            return
        }

        guard let conversationID = conversation else {
            throw ValidationError("Provide --conversation <uuid> or --all.")
        }

        let record = try await database.dbPool.read { db in
            try ConversationStore.fetch(id: conversationID, db: db, crypto: crypto)
        }
        guard let record else {
            throw ValidationError("Conversation not found: \(conversationID)")
        }
        let conversation = try DomainRecordMapper.conversation(from: record)
        let messages = try await database.dbPool.read { db in
            try MessageStore.fetch(conversationID: record.id, db: db, crypto: crypto)
                .map { try DomainRecordMapper.message(from: $0) }
        }
        let markdown = MarkdownExporter.render(conversation: conversation, messages: messages)

        if let out {
            let url = URL(fileURLWithPath: out)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(markdown.utf8).write(to: url, options: .atomic)
            print(url.path)
        } else {
            print(markdown)
        }
    }
}

// MARK: - open

struct Open: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Open the provider original URL for a conversation (ChatGPT / Claude / Gemini)."
    )

    @OptionGroup var library: LibraryOptions

    @Argument(help: "Conversation id (UUID).")
    var conversation: String

    func run() async throws {
        let database = try library.openDatabase()
        let crypto = database.crypto
        let record = try await database.dbPool.read { db in
            try ConversationStore.fetch(id: conversation, db: db, crypto: crypto)
        }
        guard let record else {
            throw ValidationError("Conversation not found: \(conversation)")
        }
        let domain = try DomainRecordMapper.conversation(from: record)
        let registry = AdapterRegistry()
        guard registry.canOpenOriginal(provider: domain.provider),
              let adapter = registry.adapter(for: domain.provider)
        else {
            throw ValidationError("Provider \(domain.provider.description) does not support openOriginal.")
        }
        try await adapter.openOriginal(locator: domain.sourceLocator)
        if let url = domain.sourceLocator.originalURL {
            print(url.absoluteString)
        } else {
            print("opened \(domain.provider.description)")
        }
    }
}

// MARK: - import

struct ImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Import conversations via registered adapters."
    )

    @OptionGroup var library: LibraryOptions

    @Option(name: .long, help: "Adapter id (Codex, ClaudeCode, Kimi, CursorLegacy, …).")
    var adapter: String?

    @Option(name: .long, help: "Export archive folder/ZIP (required for ChatGPTExport, ClaudeExport, GeminiTakeout, KimiExport).")
    var path: String?

    @Flag(name: .long, help: "Import all local-session adapters (bulkImport + liveWatch).")
    var allLocal: Bool = false

    func run() async throws {
        guard adapter != nil || allLocal else {
            throw ValidationError("Specify --adapter <id> or --all-local.")
        }
        if adapter != nil && allLocal {
            throw ValidationError("Use either --adapter or --all-local, not both.")
        }

        let database = try library.openDatabase()
        let registry = AdapterRegistry()
        let coordinator = ImportCoordinator(database: database)

        if allLocal {
            if path != nil {
                throw ValidationError("--path is only valid with --adapter for export archives.")
            }
            let adapters = registry.localSessionAdapters.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            if adapters.isEmpty {
                print("No local-session adapters registered.")
                return
            }
            for item in adapters {
                let progress = try await coordinator.run(adapter: item)
                print("\(item.identifier): \(summarize(progress))")
            }
            return
        }

        let id = adapter!
        guard registry.adapter(id: id) != nil else {
            let known = registry.adapters.map(\.identifier).sorted().joined(separator: ", ")
            throw ValidationError("Unknown adapter '\(id)'. Known: \(known)")
        }

        let item: any ConversationAdapter
        if registry.isExportArchiveAdapter(id: id) {
            guard let path else {
                throw ValidationError("Export adapter '\(id)' requires --path <export-folder>.")
            }
            let root = URL(fileURLWithPath: path)
            guard let configured = registry.exportAdapter(id: id, searchRoots: [root]) else {
                throw ValidationError("Could not configure export adapter '\(id)'.")
            }
            item = configured
        } else {
            if path != nil {
                throw ValidationError("--path is only used for export archive adapters.")
            }
            guard let resolved = registry.adapter(id: id) else {
                throw ValidationError("Unknown adapter '\(id)'.")
            }
            item = resolved
        }

        guard item.capabilities.contains(.bulkImport) else {
            throw ValidationError("Adapter '\(id)' does not support bulk import.")
        }
        let progress = try await coordinator.run(adapter: item)
        print("\(item.identifier): \(summarize(progress))")
    }
}

// MARK: - Helpers

private func summarize(_ progress: ImportProgress) -> String {
    "discovered \(progress.discovered), inserted \(progress.inserted), skipped \(progress.skipped), quarantined \(progress.quarantined)"
}

private func describeCapabilities(_ capabilities: AdapterCapabilities) -> String {
    var parts: [String] = []
    if capabilities.contains(.bulkImport) { parts.append("bulkImport") }
    if capabilities.contains(.incrementalImport) { parts.append("incremental") }
    if capabilities.contains(.liveWatch) { parts.append("liveWatch") }
    if capabilities.contains(.continueConversation) { parts.append("continue") }
    if capabilities.contains(.streaming) { parts.append("streaming") }
    if capabilities.contains(.toolCalls) { parts.append("toolCalls") }
    if capabilities.contains(.openOriginal) { parts.append("openOriginal") }
    if capabilities.contains(.branching) { parts.append("branching") }
    return parts.isEmpty ? "(none)" : parts.joined(separator: ",")
}
