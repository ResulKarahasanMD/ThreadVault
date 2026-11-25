import AdapterCore
import AppKit
import Foundation
import Observation
import ThreadVaultAdapters
import ThreadVaultDomain
import ThreadVaultImport
import ThreadVaultSearch
import ThreadVaultStorage
import UniformTypeIdentifiers

/// In-memory UI state for the three-column shell. Loads from SQLite when available.
@MainActor
@Observable
public final class ThreadVaultAppModel {
    public var rows: [ConversationRow] = []
    public var selectedSidebar: SidebarItem = .all
    public var selectedConversationID: ConversationID?
    public var messages: [Message] = []
    public var toolCallsByMessageID: [MessageID: [ToolCall]] = [:]
    public var attachmentsByMessageID: [MessageID: [Attachment]] = [:]
    public var codeArtifactsByMessageID: [MessageID: [CodeArtifact]] = [:]
    public var conversationAttachments: [Attachment] = []
    public var starredIDs: Set<ConversationID> = []
    public var savedFilters: [SavedFilter] = []
    public var quarantineCount: Int = 0
    public var quarantineRows: [QuarantineRow] = []
    public var selectedQuarantineID: String?
    public var draftPrompt: String = ""
    public var loadError: String?

    /// Sheet: name for a new saved filter bookmark.
    public var saveFilterDraftName: String = ""
    public var saveFilterSource: SidebarItem?
    public var showSaveFilterSheet = false
    public var showInspector = false
    public var showRawJSONSheet = false

    public var showImportCenter = false
    public var importAdapters: [ImportAdapterStatus] = []
    public var isImporting = false
    public var importBanner: String?

    public var isContinuing = false
    public var continueStatus: String?

    /// Library search box text; empty disables FTS filtering.
    public var searchText: String = ""
    /// Conversation IDs matched by the last FTS query (nil = no active search filter).
    public private(set) var searchMatchedConversationIDs: Set<String>?

    public let registry: AdapterRegistry

    public var isLiveLibrary: Bool { database != nil }

    /// User-picked roots for export archive adapters (ChatGPT / Claude / Gemini Takeout).
    public private(set) var exportRoots: [String: URL] = [:]

    private let database: AppDatabase?
    private let newImportWindow: TimeInterval = 7 * 24 * 60 * 60
    private var continueTask: Task<Void, Never>?

    public init(database: AppDatabase? = nil, registry: AdapterRegistry = AdapterRegistry()) {
        self.database = database
        self.registry = registry
    }

    public var selectedRow: ConversationRow? {
        guard let selectedConversationID else { return nil }
        return rows.first { $0.id == selectedConversationID }
    }

    public var selectedQuarantineRow: QuarantineRow? {
        guard let selectedQuarantineID else { return nil }
        return quarantineRows.first { $0.id == selectedQuarantineID }
    }

    public var providerCounts: [(ProviderKind, Int)] {
        var counts: [ProviderKind: Int] = [:]
        for row in rows {
            counts[row.conversation.provider, default: 0] += 1
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { SidebarItem.displayName(for: $0.0) < SidebarItem.displayName(for: $1.0) }
    }

    public var projectCounts: [(String, Int)] {
        var counts: [String: Int] = [:]
        for row in rows {
            let key = SidebarItem.projectKey(for: row.conversation.workspacePath)
            counts[key, default: 0] += 1
        }
        let labels = SidebarItem.projectDisplayNames(for: Array(counts.keys))
        return counts
            .map { ($0.key, $0.value) }
            .sorted { lhs, rhs in
                // "No Project" (empty) last; otherwise by label, then path for a stable order.
                if lhs.0.isEmpty != rhs.0.isEmpty { return !lhs.0.isEmpty }
                let order = labels[lhs.0, default: lhs.0]
                    .localizedCaseInsensitiveCompare(labels[rhs.0, default: rhs.0])
                return order == .orderedSame ? lhs.0 < rhs.0 : order == .orderedAscending
            }
    }

    public var projectLabels: [String: String] {
        SidebarItem.projectDisplayNames(
            for: rows.map { SidebarItem.projectKey(for: $0.conversation.workspacePath) }
        )
    }

    public func smartCollectionCount(_ collection: SmartCollection) -> Int {
        Self.filter(
            rows: rows,
            sidebar: .smartCollection(collection),
            starredIDs: starredIDs,
            savedFilters: savedFilters,
            now: Date(),
            newImportWindow: newImportWindow
        ).count
    }

    public func savedFilter(id: String) -> SavedFilter? {
        savedFilters.first { $0.id == id }
    }

    public func title(for item: SidebarItem) -> String {
        if case .savedFilter(let id) = item, let saved = savedFilter(id: id) {
            return saved.name
        }
        if case .project(let path) = item, let label = projectLabels[path] {
            return label
        }
        return item.title
    }

    public var filteredRows: [ConversationRow] {
        var result = Self.filter(
            rows: rows,
            sidebar: selectedSidebar,
            starredIDs: starredIDs,
            savedFilters: savedFilters,
            now: Date(),
            newImportWindow: newImportWindow
        )
        if let matched = searchMatchedConversationIDs {
            result = result.filter { matched.contains($0.id.rawValue.uuidString) }
        }
        return result
    }

    public var canContinueSelected: Bool {
        selectedRow?.canContinue == true
    }

    public var canOpenOriginalSelected: Bool {
        selectedRow?.canOpenOriginal == true
    }

    public func applySearchText(_ text: String) async {
        searchText = text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchMatchedConversationIDs = nil
            return
        }
        guard let database else {
            // Preview: substring filter over loaded titles/messages.
            let needle = trimmed.lowercased()
            let ids = Set(
                rows.compactMap { row -> String? in
                    row.conversation.title.lowercased().contains(needle)
                        ? row.id.rawValue.uuidString
                        : nil
                }
            )
            searchMatchedConversationIDs = ids
            return
        }
        do {
            let ids = try await database.dbPool.read { db in
                try ThreadVaultSearch.conversationIDs(matching: trimmed, db: db)
            }
            searchMatchedConversationIDs = Set(ids)
        } catch {
            loadError = error.localizedDescription
            searchMatchedConversationIDs = []
        }
    }

    public func reload() {
        loadError = nil
        guard let database else {
            applyPreviewFixtures()
            return
        }
        do {
            let registry = self.registry
            let crypto = database.crypto
            let loaded = try database.dbPool.read { db -> (
                rows: [ConversationRow],
                quarantine: [QuarantineRow],
                stars: Set<String>,
                filters: [SavedFilter]
            ) in
                let records = try ConversationStore.fetchAll(db: db, crypto: crypto)
                let rows = try records.map { record -> ConversationRow in
                    let conversation = try DomainRecordMapper.conversation(from: record)
                    let count = try MessageStore.count(conversationID: record.id, db: db)
                    let toolCount = try ToolCallStore.count(conversationID: record.id, db: db)
                    let attachmentCount = try AttachmentStore.count(conversationID: record.id, db: db)
                    let codeArtifactCount = try CodeArtifactStore.count(conversationID: record.id, db: db)
                    return ConversationRow(
                        conversation: conversation,
                        messageCount: count,
                        canContinue: registry.canContinue(provider: conversation.provider),
                        canOpenOriginal: registry.canOpenOriginal(provider: conversation.provider),
                        toolCallCount: toolCount,
                        attachmentCount: attachmentCount,
                        codeArtifactCount: codeArtifactCount
                    )
                }
                let quarantine = try QuarantineStore.fetchAll(db: db, crypto: crypto)
                    .map { QuarantineRow.from($0) }
                let stars = try StarStore.fetchAllIDs(db: db)
                let filters = try SavedFilterStore.fetchAll(db: db).map(SavedFilter.init(record:))
                return (rows, quarantine, stars, filters)
            }
            rows = loaded.rows
            quarantineRows = loaded.quarantine
            quarantineCount = loaded.quarantine.count
            starredIDs = Set(loaded.stars.compactMap { uuidString -> ConversationID? in
                guard let uuid = UUID(uuidString: uuidString) else { return nil }
                return ConversationID(uuid)
            })
            savedFilters = loaded.filters
            reconcileSelection()
            reconcileQuarantineSelection()
            if selectedSidebar == .quarantine {
                // Detail shows quarantine; leave conversation messages alone.
            } else if let selectedConversationID {
                try loadMessages(for: selectedConversationID)
            } else {
                messages = []
                toolCallsByMessageID = [:]
                attachmentsByMessageID = [:]
                codeArtifactsByMessageID = [:]
                conversationAttachments = []
            }
        } catch {
            loadError = error.localizedDescription
            rows = []
            messages = []
            toolCallsByMessageID = [:]
            attachmentsByMessageID = [:]
            codeArtifactsByMessageID = [:]
            conversationAttachments = []
            quarantineRows = []
            quarantineCount = 0
            starredIDs = []
            savedFilters = []
        }
    }

    public func selectConversation(_ id: ConversationID?) {
        selectedConversationID = id
        draftPrompt = ""
        guard let id else {
            messages = []
            toolCallsByMessageID = [:]
            attachmentsByMessageID = [:]
            codeArtifactsByMessageID = [:]
            conversationAttachments = []
            return
        }
        do {
            try loadMessages(for: id)
        } catch {
            loadError = error.localizedDescription
            messages = []
            toolCallsByMessageID = [:]
            attachmentsByMessageID = [:]
            codeArtifactsByMessageID = [:]
            conversationAttachments = []
        }
    }

    public func selectQuarantine(_ id: String?) {
        selectedQuarantineID = id
    }

    public func dismissQuarantine(id: String) async {
        guard let database else {
            quarantineRows.removeAll { $0.id == id }
            quarantineCount = quarantineRows.count
            reconcileQuarantineSelection()
            return
        }
        do {
            try await database.dbPool.write { db in
                try QuarantineStore.delete(id: id, db: db)
            }
            quarantineRows.removeAll { $0.id == id }
            quarantineCount = quarantineRows.count
            reconcileQuarantineSelection()
        } catch {
            loadError = error.localizedDescription
        }
    }

    public func toggleStar(_ id: ConversationID) {
        let shouldStar = !starredIDs.contains(id)
        if shouldStar {
            starredIDs.insert(id)
        } else {
            starredIDs.remove(id)
        }
        guard let database else { return }
        do {
            try database.dbPool.write { db in
                try StarStore.setStarred(id.rawValue.uuidString, starred: shouldStar, db: db)
            }
        } catch {
            // Roll back in-memory state on failure.
            if shouldStar {
                starredIDs.remove(id)
            } else {
                starredIDs.insert(id)
            }
            loadError = error.localizedDescription
        }
    }

    /// Present a save panel and write the selected conversation as Markdown.
    public func exportSelectedMarkdown() {
        guard let row = selectedRow else { return }
        let markdown = MarkdownExporter.render(conversation: row.conversation, messages: messages)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = MarkdownExporter.suggestedFilename(for: row.conversation)
        panel.title = "Export Markdown"
        panel.message = "Save a portable Markdown copy of this conversation."
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(markdown.utf8).write(to: url, options: .atomic)
            continueStatus = "Exported \(url.lastPathComponent)"
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Open the provider's original conversation URL (ChatGPT / Claude / Gemini Takeout).
    public func openOriginalSelected() {
        guard let row = selectedRow, row.canOpenOriginal else { return }
        guard let adapter = registry.adapter(for: row.conversation.provider) else {
            continueStatus = "No adapter for this provider"
            return
        }
        Task { @MainActor in
            do {
                try await adapter.openOriginal(locator: row.conversation.sourceLocator)
                continueStatus = "Opened original"
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    public func beginSaveFilter(from item: SidebarItem) {
        guard item.canBookmark else { return }
        saveFilterSource = item
        saveFilterDraftName = title(for: item)
        showSaveFilterSheet = true
    }

    public func confirmSaveFilter() async {
        let name = saveFilterDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let source = saveFilterSource, !name.isEmpty,
              let filter = SavedFilter.bookmark(from: source, name: name)
        else {
            showSaveFilterSheet = false
            return
        }
        showSaveFilterSheet = false
        saveFilterSource = nil
        saveFilterDraftName = ""

        if let database {
            do {
                let record = SavedFilterRecord(
                    id: filter.id,
                    name: filter.name,
                    kind: filter.kind,
                    payload: filter.payload,
                    createdAt: filter.createdAt
                )
                try await database.dbPool.write { db in
                    try SavedFilterStore.insert(record, db: db)
                }
                savedFilters.append(filter)
            } catch {
                loadError = error.localizedDescription
            }
        } else {
            savedFilters.append(filter)
        }
    }

    public func deleteSavedFilter(id: String) async {
        if let database {
            do {
                try await database.dbPool.write { db in
                    try SavedFilterStore.delete(id: id, db: db)
                }
            } catch {
                loadError = error.localizedDescription
                return
            }
        }
        savedFilters.removeAll { $0.id == id }
        if case .savedFilter(let selected) = selectedSidebar, selected == id {
            selectedSidebar = .all
            selectConversation(filteredRows.first?.id)
        }
    }

    public func sendContinue() {
        guard !isContinuing else { return }
        let text = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let row = selectedRow, row.canContinue else { return }
        guard let adapter = registry.adapter(for: row.conversation.provider) else {
            continueStatus = "No adapter for this provider"
            return
        }

        draftPrompt = ""
        continueTask?.cancel()
        continueTask = Task { @MainActor in
            await self.performContinue(
                text: text,
                row: row,
                adapter: adapter
            )
        }
    }

    /// Test/helper entry that awaits the full continue turn.
    public func sendContinueAndWait() async {
        guard !isContinuing else { return }
        let text = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let row = selectedRow, row.canContinue else { return }
        guard let adapter = registry.adapter(for: row.conversation.provider) else {
            continueStatus = "No adapter for this provider"
            return
        }

        draftPrompt = ""
        continueTask?.cancel()
        await performContinue(text: text, row: row, adapter: adapter)
    }

    public func cancelContinue() {
        continueTask?.cancel()
        continueTask = nil
        isContinuing = false
        continueStatus = "Cancelled"
    }

    public func refreshImportDiscoveries() async {
        let previous = Dictionary(uniqueKeysWithValues: importAdapters.map { ($0.adapterID, $0.lastSummary) })
        var statuses: [ImportAdapterStatus] = []
        for adapter in registry.adapters(with: .bulkImport) {
            let needsFolder = registry.isExportArchiveAdapter(id: adapter.identifier)
            let root = exportRoots[adapter.identifier]
            var count: Int?
            if isLiveLibrary {
                if needsFolder, root == nil {
                    count = nil
                } else if let configured = adapterForImport(id: adapter.identifier) {
                    count = (try? await configured.discoverSources())?.count
                }
            }
            statuses.append(
                ImportAdapterStatus(
                    adapterID: adapter.identifier,
                    displayName: adapter.displayName,
                    discoveredCount: count,
                    lastSummary: previous[adapter.identifier] ?? nil,
                    requiresExportFolder: needsFolder,
                    exportFolderPath: root?.path
                )
            )
        }
        importAdapters = statuses.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    /// Present an open panel and bind the chosen folder/file to an export archive adapter.
    public func chooseExportFolder(for adapterID: String) {
        guard registry.isExportArchiveAdapter(id: adapterID) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.folder, .json, .html, .zip]
        panel.prompt = "Choose"
        panel.message = "Select an export folder, .zip, or conversations/My Activity file for \(adapterID)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setExportRoot(adapterID: adapterID, url: url)
        Task { await refreshImportDiscoveries() }
    }

    public func setExportRoot(adapterID: String, url: URL?) {
        if let url {
            exportRoots[adapterID] = url
        } else {
            exportRoots.removeValue(forKey: adapterID)
        }
    }

    public func runImport(adapterID: String) async {
        guard let database else {
            importBanner = "Live library required for import."
            return
        }
        guard let base = registry.adapter(id: adapterID) else {
            importBanner = "Unknown adapter: \(adapterID)"
            return
        }
        if registry.isExportArchiveAdapter(id: adapterID), exportRoots[adapterID] == nil {
            importBanner = "\(base.displayName): choose an export folder first."
            return
        }
        guard let adapter = adapterForImport(id: adapterID) else {
            importBanner = "Unknown adapter: \(adapterID)"
            return
        }
        isImporting = true
        importBanner = "Importing \(adapter.displayName)…"
        defer { isImporting = false }

        do {
            let coordinator = ImportCoordinator(database: database)
            let progress = try await coordinator.run(adapter: adapter)
            let summary = Self.summarize(progress)
            updateImportSummary(adapterID: adapterID, summary: summary)
            importBanner = "\(adapter.displayName): \(summary)"
            reload()
        } catch {
            importBanner = "\(adapter.displayName) failed: \(error.localizedDescription)"
            updateImportSummary(adapterID: adapterID, summary: "failed")
        }
    }

    public func runImportAllLocal() async {
        guard isLiveLibrary else {
            importBanner = "Live library required for import."
            return
        }
        isImporting = true
        defer { isImporting = false }

        var parts: [String] = []
        for adapter in registry.localSessionAdapters.sorted(by: {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }) {
            guard let database else { continue }
            do {
                let coordinator = ImportCoordinator(database: database)
                let progress = try await coordinator.run(adapter: adapter)
                let summary = Self.summarize(progress)
                updateImportSummary(adapterID: adapter.identifier, summary: summary)
                parts.append("\(adapter.displayName) \(summary)")
            } catch {
                parts.append("\(adapter.displayName) failed")
                updateImportSummary(adapterID: adapter.identifier, summary: "failed")
            }
        }
        importBanner = parts.isEmpty ? "No local session adapters." : parts.joined(separator: " · ")
        reload()
    }

    /// Adapter instance used for discover/import — export adapters get the picked root.
    public func adapterForImport(id: String) -> (any ConversationAdapter)? {
        if registry.isExportArchiveAdapter(id: id) {
            guard let root = exportRoots[id] else { return nil }
            return registry.exportAdapter(id: id, searchRoots: [root])
        }
        return registry.adapter(id: id)
    }

    private func performContinue(
        text: String,
        row: ConversationRow,
        adapter: any ConversationAdapter
    ) async {
        isContinuing = true
        continueStatus = "Sending…"
        defer {
            isContinuing = false
            continueTask = nil
        }

        let conversation = row.conversation
        let priorMessages = messages.compactMap { message -> OutgoingChatMessage? in
            switch message.role {
            case .user, .assistant, .system, .thinking, .tool:
                return OutgoingChatMessage(role: message.role, content: message.contentMarkdown)
            case .unknown:
                return nil
            }
        }

        let nextSequence = (messages.map(\.sequenceNumber).max() ?? -1) + 1
        let userMessage = Message(
            conversationID: conversation.id,
            role: .user,
            contentMarkdown: text,
            createdAt: Date(),
            sequenceNumber: nextSequence,
            contentHash: ContentHasher.hashMessage(role: .user, text: text, externalID: nil)
        )
        messages.append(userMessage)
        persistMessages([userMessage], conversation: conversation)

        var streamState = ContinueStreamState(
            messages: messages,
            nextSequence: nextSequence + 1,
            status: "Streaming…"
        )
        continueStatus = streamState.status

        let workingDirectory = conversation.workspacePath.map { URL(fileURLWithPath: $0) }
        let prompt = OutgoingPrompt(
            text: text,
            model: conversation.model,
            workingDirectory: workingDirectory,
            priorMessages: priorMessages
        )

        do {
            for try await event in adapter.continueConversation(
                locator: conversation.sourceLocator,
                prompt: prompt
            ) {
                if Task.isCancelled {
                    continueStatus = "Cancelled"
                    updateRowMessageCount(conversationID: conversation.id, count: messages.count)
                    return
                }
                ContinueStreamReducer.apply(event, to: &streamState)
                messages = streamState.messages
                if let status = streamState.status {
                    continueStatus = status
                }
            }

            if let userIndex = messages.firstIndex(where: { $0.id == userMessage.id }) {
                let afterUser = Array(messages.suffix(from: userIndex + 1))
                persistMessages(afterUser, conversation: conversation)
            }
            updateRowMessageCount(conversationID: conversation.id, count: messages.count)
            touchConversation(conversation)

            if streamState.didFinish {
                continueStatus = streamState.status ?? "Finished"
            } else if continueStatus == "Streaming…" || continueStatus == "Sending…" {
                continueStatus = "Finished"
            }
        } catch is CancellationError {
            continueStatus = "Cancelled"
            updateRowMessageCount(conversationID: conversation.id, count: messages.count)
        } catch {
            continueStatus = "Continue failed: \(error.localizedDescription)"
            updateRowMessageCount(conversationID: conversation.id, count: messages.count)
        }
    }

    private func updateRowMessageCount(conversationID: ConversationID, count: Int) {
        guard let index = rows.firstIndex(where: { $0.id == conversationID }) else { return }
        rows[index].messageCount = count
        rows[index].conversation.updatedAt = Date()
        rows.sort { $0.conversation.updatedAt > $1.conversation.updatedAt }
    }

    private func persistMessages(_ messagesToSave: [Message], conversation: Conversation) {
        guard let database, !messagesToSave.isEmpty else { return }
        let provider = conversation.provider.description
        let crypto = database.crypto
        do {
            try database.dbPool.write { db in
                for message in messagesToSave {
                    let record = DomainRecordMapper.messageRecord(
                        from: message,
                        provider: provider,
                        externalConversationID: conversation.externalID,
                        conversationTitle: conversation.title
                    )
                    try MessageStore.save(record, db: db, crypto: crypto)
                }
            }
        } catch {
            loadError = "Failed to persist continue turn: \(error.localizedDescription)"
        }
    }

    private func touchConversation(_ conversation: Conversation) {
        guard let database else { return }
        let updatedAt = Date()
        do {
            try database.dbPool.write { db in
                try ConversationStore.touch(
                    id: conversation.id.rawValue.uuidString,
                    updatedAt: updatedAt,
                    db: db
                )
            }
            if let index = rows.firstIndex(where: { $0.id == conversation.id }) {
                rows[index].conversation.updatedAt = updatedAt
            }
        } catch {
            loadError = "Failed to update conversation: \(error.localizedDescription)"
        }
    }

    /// Pure filter used by UI and unit tests.
    public static func filter(
        rows: [ConversationRow],
        sidebar: SidebarItem,
        starredIDs: Set<ConversationID>,
        savedFilters: [SavedFilter] = [],
        now: Date,
        newImportWindow: TimeInterval
    ) -> [ConversationRow] {
        let resolved: SidebarItem
        if case .savedFilter(let id) = sidebar,
           let saved = savedFilters.first(where: { $0.id == id }),
           let target = saved.sidebarItem
        {
            resolved = target
        } else {
            resolved = sidebar
        }

        switch resolved {
        case .all:
            return rows
        case .newImports:
            let cutoff = now.addingTimeInterval(-newImportWindow)
            return rows.filter { $0.conversation.updatedAt >= cutoff }
        case .starred:
            return rows.filter { starredIDs.contains($0.id) }
        case .provider(let provider):
            return rows.filter { $0.conversation.provider == provider }
        case .project(let path):
            return rows.filter {
                SidebarItem.projectKey(for: $0.conversation.workspacePath) == path
            }
        case .smartCollection(let collection):
            return rows.filter { matches(row: $0, collection: collection) }
        case .savedFilter:
            // Unknown / broken bookmark — show nothing.
            return []
        case .quarantine:
            return []
        }
    }

    public static func matches(row: ConversationRow, collection: SmartCollection) -> Bool {
        switch collection {
        case .continueable:
            return row.canContinue
        case .exports:
            return row.conversation.importMethod == .exportArchive
        case .localSessions:
            return row.conversation.importMethod == .localSession
        case .largeThreads:
            return row.messageCount >= 10
        }
    }

    public static func preview() -> ThreadVaultAppModel {
        let model = ThreadVaultAppModel(database: nil)
        model.applyPreviewFixtures()
        return model
    }

    /// Opens `~/Library/Application Support/ThreadVault`.
    public static func live() throws -> ThreadVaultAppModel {
        let paths = try AppSupportPaths.live()
        let database = try AppDatabase.open(paths: paths)
        return ThreadVaultAppModel(database: database)
    }

    /// Preferred app entry: live DB, falling back to preview with an error banner.
    public static func openDefault() -> ThreadVaultAppModel {
        do {
            return try live()
        } catch {
            let model = preview()
            model.loadError =
                "Could not open library (\(error.localizedDescription)). Showing preview data."
            return model
        }
    }

    public static func summarize(_ progress: ImportProgress) -> String {
        "discovered \(progress.discovered), inserted \(progress.inserted), skipped \(progress.skipped), quarantined \(progress.quarantined)"
    }

    private func updateImportSummary(adapterID: String, summary: String) {
        if let index = importAdapters.firstIndex(where: { $0.adapterID == adapterID }) {
            importAdapters[index].lastSummary = summary
        }
    }

    public func toolCalls(for messageID: MessageID) -> [ToolCall] {
        toolCallsByMessageID[messageID] ?? []
    }

    public func attachments(for messageID: MessageID) -> [Attachment] {
        attachmentsByMessageID[messageID] ?? []
    }

    public func codeArtifacts(for messageID: MessageID) -> [CodeArtifact] {
        codeArtifactsByMessageID[messageID] ?? []
    }

    public var selectedTokenTotals: (prompt: Int, completion: Int, total: Int)? {
        var prompt = 0
        var completion = 0
        var total = 0
        var any = false
        for message in messages {
            guard let usage = message.tokenUsage else { continue }
            any = true
            prompt += usage.promptTokens ?? 0
            completion += usage.completionTokens ?? 0
            total += usage.totalTokens ?? ((usage.promptTokens ?? 0) + (usage.completionTokens ?? 0))
        }
        return any ? (prompt, completion, total) : nil
    }

    public var messagesAllRawJSON: String {
        let chunks = messages.compactMap { message -> String? in
            guard let raw = message.rawJSON, !raw.isEmpty else { return nil }
            let body = String(data: raw, encoding: .utf8) ?? raw.base64EncodedString()
            return "// \(message.role.description) \(message.id.rawValue.uuidString)\n\(body)"
        }
        return chunks.joined(separator: "\n\n")
    }

    public func openAttachment(_ attachment: Attachment) {
        let url = URL(fileURLWithPath: attachment.localObjectPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            _ = NSWorkspace.shared.open(url)
            continueStatus = "Opened \(attachment.filename)"
        } else {
            loadError = "Attachment file missing: \(attachment.localObjectPath)"
        }
    }

    private func loadMessages(for id: ConversationID) throws {
        guard let database else {
            messages = Self.previewMessages(for: id, in: rows)
            toolCallsByMessageID = Self.previewToolCalls(for: id, messages: messages)
            let previewAttachments = Self.previewAttachments(for: id, messages: messages)
            conversationAttachments = previewAttachments
            attachmentsByMessageID = Dictionary(grouping: previewAttachments, by: \.messageID)
            codeArtifactsByMessageID = Self.previewCodeArtifacts(for: id, messages: messages)
            return
        }
        let key = id.rawValue.uuidString
        let crypto = database.crypto
        let loaded = try database.dbPool.read { db -> ([Message], [ToolCall], [Attachment], [CodeArtifact]) in
            let records = try MessageStore.fetch(conversationID: key, db: db, crypto: crypto)
            let messages = try records.map { try DomainRecordMapper.message(from: $0) }
            let tools = try ToolCallStore.fetch(conversationID: key, db: db)
                .map { try DomainRecordMapper.toolCall(from: $0) }
            let attachments = try AttachmentStore.fetch(conversationID: key, db: db)
                .map { try DomainRecordMapper.attachment(from: $0) }
            let artifacts = try CodeArtifactStore.fetch(conversationID: key, db: db)
                .map { try DomainRecordMapper.codeArtifact(from: $0) }
            return (messages, tools, attachments, artifacts)
        }
        messages = loaded.0
        toolCallsByMessageID = Dictionary(grouping: loaded.1, by: \.messageID)
        conversationAttachments = loaded.2
        attachmentsByMessageID = Dictionary(grouping: loaded.2, by: \.messageID)
        codeArtifactsByMessageID = Dictionary(grouping: loaded.3, by: \.messageID)
    }

    private func reconcileSelection() {
        let visible = filteredRows
        if let selectedConversationID,
           visible.contains(where: { $0.id == selectedConversationID })
        {
            return
        }
        selectedConversationID = visible.first?.id
    }

    private func reconcileQuarantineSelection() {
        if let selectedQuarantineID,
           quarantineRows.contains(where: { $0.id == selectedQuarantineID })
        {
            return
        }
        selectedQuarantineID = quarantineRows.first?.id
    }

    private func applyPreviewFixtures() {
        let fixtures = Self.makePreviewRows(registry: registry)
        rows = fixtures
        quarantineRows = [
            QuarantineRow(
                id: "preview-quarantine-1",
                adapterID: "Codex",
                sourceFile: "/tmp/preview/rollout.jsonl",
                sourceLineNumber: 12,
                error: "invalid JSONL line",
                rawPreview: #"{not-valid-json"#,
                rawByteCount: 16,
                createdAt: Date().addingTimeInterval(-600)
            ),
        ]
        quarantineCount = quarantineRows.count
        selectedQuarantineID = quarantineRows.first?.id
        savedFilters = [
            SavedFilter(
                id: "preview-saved-exports",
                name: "My Exports",
                kind: "smartCollection",
                payload: SmartCollection.exports.rawValue
            ),
        ]
        if selectedConversationID == nil {
            selectedConversationID = fixtures.first?.id
        }
        if let selectedConversationID {
            messages = Self.previewMessages(for: selectedConversationID, in: fixtures)
            toolCallsByMessageID = Self.previewToolCalls(for: selectedConversationID, messages: messages)
            let previewAttachments = Self.previewAttachments(for: selectedConversationID, messages: messages)
            conversationAttachments = previewAttachments
            attachmentsByMessageID = Dictionary(grouping: previewAttachments, by: \.messageID)
            codeArtifactsByMessageID = Self.previewCodeArtifacts(for: selectedConversationID, messages: messages)
        }
    }

    private static func makePreviewRows(registry: AdapterRegistry) -> [ConversationRow] {
        let now = Date()
        let codexID = ConversationID()
        let exportID = ConversationID()
        let ollamaID = ConversationID()

        let codex = Conversation(
            id: codexID,
            provider: .codex,
            externalID: "session-preview-1",
            title: "Refactor import pipeline",
            createdAt: now.addingTimeInterval(-86_400),
            updatedAt: now.addingTimeInterval(-3_600),
            model: "gpt-5",
            workspacePath: "/Users/example/Developer/ThreadVault",
            sourceLocator: SourceLocator(provider: .codex, sessionID: "session-preview-1"),
            importMethod: .localSession,
            rawContentHash: ContentHash(String(repeating: "a", count: 64))
        )
        let export = Conversation(
            id: exportID,
            provider: .chatgpt,
            externalID: "export-preview-1",
            title: "Product naming brainstorm",
            createdAt: now.addingTimeInterval(-604_800),
            updatedAt: now.addingTimeInterval(-172_800),
            model: "gpt-4o",
            sourceLocator: SourceLocator(
                provider: .chatgpt,
                externalConversationID: "export-preview-1"
            ),
            importMethod: .exportArchive,
            rawContentHash: ContentHash(String(repeating: "b", count: 64))
        )
        let ollama = Conversation(
            id: ollamaID,
            provider: .ollama,
            title: "Local notes with llama",
            createdAt: now.addingTimeInterval(-7_200),
            updatedAt: now.addingTimeInterval(-600),
            model: "llama3.2",
            workspacePath: "/Users/example/Notes",
            sourceLocator: SourceLocator(provider: .ollama),
            importMethod: .liveHTTP,
            rawContentHash: ContentHash(String(repeating: "c", count: 64))
        )

        return [
            ConversationRow(
                conversation: ollama,
                messageCount: 2,
                canContinue: registry.canContinue(provider: .ollama),
                canOpenOriginal: registry.canOpenOriginal(provider: .ollama),
                toolCallCount: 0,
                attachmentCount: 0,
                codeArtifactCount: 0
            ),
            ConversationRow(
                conversation: codex,
                messageCount: 3,
                canContinue: registry.canContinue(provider: .codex),
                canOpenOriginal: registry.canOpenOriginal(provider: .codex),
                toolCallCount: 1,
                attachmentCount: 0,
                codeArtifactCount: 1
            ),
            ConversationRow(
                conversation: export,
                messageCount: 2,
                canContinue: registry.canContinue(provider: .chatgpt),
                canOpenOriginal: registry.canOpenOriginal(provider: .chatgpt),
                toolCallCount: 0,
                attachmentCount: 1,
                codeArtifactCount: 0
            ),
        ]
    }

    private static func previewCodeArtifacts(for id: ConversationID, messages: [Message]) -> [MessageID: [CodeArtifact]] {
        guard let assistant = messages.first(where: { $0.role == .assistant }),
              messages.count >= 3
        else { return [:] }
        let artifact = CodeArtifact(
            conversationID: id,
            messageID: assistant.id,
            repositoryPath: "/Users/example/Developer/ThreadVault",
            filePath: "Sources/Example.swift",
            operation: .modify,
            unifiedDiff: """
            --- a/Sources/Example.swift
            +++ b/Sources/Example.swift
            @@ -1,3 +1,4 @@
             struct Example {
            -    let value = 1
            +    let value = 2
            +    let flag = true
             }
            """
        )
        return [assistant.id: [artifact]]
    }

    private static func previewAttachments(for id: ConversationID, messages: [Message]) -> [Attachment] {
        guard let user = messages.first(where: { $0.role == .user }),
              messages.count == 2
        else { return [] }
        // Seed only for the short ChatGPT export preview thread.
        return [
            Attachment(
                conversationID: id,
                messageID: user.id,
                filename: "brief.txt",
                mimeType: "text/plain",
                size: 42,
                contentHash: ContentHash(String(repeating: "e", count: 64)),
                localObjectPath: "/tmp/threadvault-preview-brief.txt",
                originalSource: "export"
            ),
        ]
    }

    private static func previewToolCalls(for id: ConversationID, messages: [Message]) -> [MessageID: [ToolCall]] {
        guard let assistant = messages.first(where: { $0.role == .assistant }) else { return [:] }
        // Only seed tool calls for the codex preview thread.
        guard messages.count >= 3 else { return [:] }
        let tool = ToolCall(
            messageID: assistant.id,
            toolName: "Bash",
            argumentsJSON: Data(#"{"command":"ls"}"#.utf8),
            resultJSON: Data("ok\n".utf8),
            startedAt: assistant.createdAt,
            finishedAt: assistant.createdAt.addingTimeInterval(1),
            exitCode: 0
        )
        return [assistant.id: [tool]]
    }

    private static func previewMessages(for id: ConversationID, in rows: [ConversationRow]) -> [Message] {
        guard let row = rows.first(where: { $0.id == id }) else { return [] }
        let now = Date()
        let hash = ContentHash(String(repeating: "d", count: 64))
        switch row.conversation.provider {
        case .codex:
            return [
                Message(
                    conversationID: id,
                    role: .user,
                    contentMarkdown: "Can we tighten the import dedup rules?",
                    createdAt: now.addingTimeInterval(-3_500),
                    sequenceNumber: 0,
                    contentHash: hash
                ),
                Message(
                    conversationID: id,
                    role: .thinking,
                    contentMarkdown: "Considering hash + external ID precedence.",
                    createdAt: now.addingTimeInterval(-3_400),
                    sequenceNumber: 1,
                    contentHash: hash
                ),
                Message(
                    conversationID: id,
                    role: .assistant,
                    contentMarkdown:
                        "Yes — prefer external triple when present, otherwise content hash + sequence.",
                    createdAt: now.addingTimeInterval(-3_300),
                    model: row.conversation.model,
                    sequenceNumber: 2,
                    contentHash: hash
                ),
            ]
        case .ollama:
            return [
                Message(
                    conversationID: id,
                    role: .user,
                    contentMarkdown: "Summarize tonight's notes.",
                    createdAt: now.addingTimeInterval(-500),
                    sequenceNumber: 0,
                    contentHash: hash
                ),
                Message(
                    conversationID: id,
                    role: .assistant,
                    contentMarkdown:
                        "Three themes: UI shell, store fetch APIs, and capability-gated continue.",
                    createdAt: now.addingTimeInterval(-400),
                    model: row.conversation.model,
                    sequenceNumber: 1,
                    contentHash: hash
                ),
            ]
        default:
            return [
                Message(
                    conversationID: id,
                    role: .user,
                    contentMarkdown: "Help me pick a product name.",
                    createdAt: now.addingTimeInterval(-172_000),
                    sequenceNumber: 0,
                    contentHash: hash
                ),
                Message(
                    conversationID: id,
                    role: .assistant,
                    contentMarkdown:
                        "ThreadVault keeps the archive metaphor without sounding like a chat client.",
                    createdAt: now.addingTimeInterval(-171_900),
                    model: row.conversation.model,
                    sequenceNumber: 1,
                    contentHash: hash
                ),
            ]
        }
    }
}
