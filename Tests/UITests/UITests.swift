import AdapterCore
import Foundation
import Testing
import ThreadVaultAdapters
import ThreadVaultDomain
import ThreadVaultStorage
import ThreadVaultUI

@Suite("UITests")
struct UITests {
    @Test("sidebar filter selects all / provider / starred / new imports")
    @MainActor
    func sidebarFilter() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recentID = ConversationID()
        let oldID = ConversationID()
        let hash = ContentHash(String(repeating: "e", count: 64))

        let recent = ConversationRow(
            conversation: Conversation(
                id: recentID,
                provider: .codex,
                title: "Recent",
                createdAt: now.addingTimeInterval(-100),
                updatedAt: now.addingTimeInterval(-50),
                sourceLocator: SourceLocator(provider: .codex),
                importMethod: .localSession,
                rawContentHash: hash
            ),
            messageCount: 1,
            canContinue: true
        )
        let old = ConversationRow(
            conversation: Conversation(
                id: oldID,
                provider: .chatgpt,
                title: "Old export",
                createdAt: now.addingTimeInterval(-1_000_000),
                updatedAt: now.addingTimeInterval(-900_000),
                sourceLocator: SourceLocator(provider: .chatgpt),
                importMethod: .exportArchive,
                rawContentHash: hash
            ),
            messageCount: 2,
            canContinue: false
        )
        let rows = [recent, old]
        let window: TimeInterval = 7 * 24 * 60 * 60

        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .all,
                starredIDs: [],
                now: now,
                newImportWindow: window
            ).count == 2
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .provider(.codex),
                starredIDs: [],
                now: now,
                newImportWindow: window
            ).map(\.id) == [recentID]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .starred,
                starredIDs: [oldID],
                now: now,
                newImportWindow: window
            ).map(\.id) == [oldID]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .newImports,
                starredIDs: [],
                now: now,
                newImportWindow: window
            ).map(\.id) == [recentID]
        )
    }

    @Test("project and smart collection filters")
    @MainActor
    func projectAndSmartCollectionFilters() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hash = ContentHash(String(repeating: "e", count: 64))
        let workspace = "/Users/example/Developer/ThreadVault"
        let withProject = ConversationRow(
            conversation: Conversation(
                id: ConversationID(),
                provider: .codex,
                title: "In project",
                createdAt: now,
                updatedAt: now,
                workspacePath: workspace,
                sourceLocator: SourceLocator(provider: .codex),
                importMethod: .localSession,
                rawContentHash: hash
            ),
            messageCount: 12,
            canContinue: true
        )
        let export = ConversationRow(
            conversation: Conversation(
                id: ConversationID(),
                provider: .chatgpt,
                title: "Export",
                createdAt: now,
                updatedAt: now,
                sourceLocator: SourceLocator(provider: .chatgpt),
                importMethod: .exportArchive,
                rawContentHash: hash
            ),
            messageCount: 2,
            canContinue: false
        )
        let rows = [withProject, export]

        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .project(workspace),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [withProject.id]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .project(""),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [export.id]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .smartCollection(.continueable),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [withProject.id]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .smartCollection(.exports),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [export.id]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .smartCollection(.localSessions),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [withProject.id]
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: rows,
                sidebar: .smartCollection(.largeThreads),
                starredIDs: [],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [withProject.id]
        )
        #expect(SidebarItem.projectDisplayName(workspace) == "ThreadVault")
        #expect(SidebarItem.projectDisplayName("") == "No Project")
    }

    @Test("project labels add parent folders only when folder names collide")
    func projectLabelsDisambiguateCollisions() {
        let labels = SidebarItem.projectDisplayNames(for: [
            "/Users/example/Notes",
            "",
            "/Users/example/codex",
            "/srv/disk/EXAMPLE-DRIVE/codex",
            "/a/x/tool",
            "/b/x/tool",
            "/x/app",
            "/a/x/app",
        ])
        #expect(labels["/Users/example/Notes"] == "Notes")
        #expect(labels[""] == "No Project")
        #expect(labels["/Users/example/codex"] == "codex — example")
        #expect(labels["/srv/disk/EXAMPLE-DRIVE/codex"] == "codex — EXAMPLE-DRIVE")
        #expect(labels["/a/x/tool"] == "tool — a/x")
        #expect(labels["/b/x/tool"] == "tool — b/x")
        #expect(labels["/x/app"] == "app — /x")
        #expect(labels["/a/x/app"] == "app — a/x")
    }

    @Test("slash command markup parses into command name and arguments")
    func slashCommandInvocations() {
        #expect(
            SlashCommandContent.parse(
                "<command-message>hafiza</command-message>\n<command-name>/hafiza</command-name>"
            ) == .invocation(name: "/hafiza", arguments: nil)
        )
        #expect(
            SlashCommandContent.parse(
                "<command-name>/code-review</command-name>\n<command-message>code-review</command-message>\n<command-args>high\n--fix</command-args>"
            ) == .invocation(name: "/code-review", arguments: "high\n--fix")
        )
        #expect(
            SlashCommandContent.parse(
                "<command-name>model</command-name><command-message>model</command-message><command-args> </command-args>"
            ) == .invocation(name: "/model", arguments: nil)
        )
    }

    @Test("local command output is unwrapped and ordinary text is left alone")
    func slashCommandOutputAndPlainText() {
        #expect(
            SlashCommandContent.parse(
                "<local-command-stdout>Set model to \u{1B}[1mOpus\u{1B}[22m</local-command-stdout>"
            ) == .localOutput("Set model to Opus")
        )
        #expect(SlashCommandContent.parse("Use <command-name>/x</command-name> in the docs") == nil)
        #expect(SlashCommandContent.parse("<command-message>only a message</command-message>") == nil)
        #expect(SlashCommandContent.parse("hello") == nil)
    }

    @Test("sidebar project rows and list title use disambiguated labels")
    @MainActor
    func projectCountsUseDisambiguatedLabels() {
        let model = ThreadVaultAppModel()
        model.rows = [
            projectRow("/srv/disk/EXAMPLE-DRIVE/codex"),
            projectRow("/Users/example/codex"),
            projectRow("/Users/example/codex"),
        ]
        #expect(model.projectCounts.map(\.0) == ["/Users/example/codex", "/srv/disk/EXAMPLE-DRIVE/codex"])
        #expect(model.projectCounts.map(\.1) == [2, 1])
        #expect(model.projectLabels["/Users/example/codex"] == "codex — example")
        #expect(model.title(for: .project("/srv/disk/EXAMPLE-DRIVE/codex")) == "codex — EXAMPLE-DRIVE")
    }

    @Test("preview model exposes project counts and smart collections")
    @MainActor
    func previewProjectsAndCollections() {
        let model = ThreadVaultAppModel.preview()
        #expect(model.projectCounts.count >= 2)
        #expect(model.smartCollectionCount(.continueable) >= 1)
        #expect(model.smartCollectionCount(.exports) >= 1)
        #expect(model.smartCollectionCount(.localSessions) >= 1)
    }

    @Test("saved filter bookmark resolves to underlying sidebar filter")
    @MainActor
    func savedFilterResolves() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hash = ContentHash(String(repeating: "e", count: 64))
        let export = ConversationRow(
            conversation: Conversation(
                id: ConversationID(),
                provider: .chatgpt,
                title: "Export",
                createdAt: now,
                updatedAt: now,
                sourceLocator: SourceLocator(provider: .chatgpt),
                importMethod: .exportArchive,
                rawContentHash: hash
            ),
            messageCount: 2,
            canContinue: false
        )
        let saved = SavedFilter(
            id: "sf1",
            name: "My Exports",
            kind: "smartCollection",
            payload: "exports"
        )
        #expect(
            ThreadVaultAppModel.filter(
                rows: [export],
                sidebar: .savedFilter("sf1"),
                starredIDs: [],
                savedFilters: [saved],
                now: now,
                newImportWindow: 0
            ).map(\.id) == [export.id]
        )
    }

    @Test("stars and saved filters load from live database")
    @MainActor
    func starsAndFiltersPersistInModel() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_300)
        _ = try await db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID.uuidString,
                    provider: "codex",
                    title: "Persist star",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "localSession",
                    rawContentHash: String(repeating: "b", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
        }

        let model = ThreadVaultAppModel(database: db)
        model.reload()
        #expect(model.rows.count == 1)
        model.toggleStar(ConversationID(conversationID))
        #expect(model.starredIDs.contains(ConversationID(conversationID)))

        model.beginSaveFilter(from: .smartCollection(.exports))
        model.saveFilterDraftName = "Exports forever"
        await model.confirmSaveFilter()
        #expect(model.savedFilters.contains { $0.name == "Exports forever" })

        let reloaded = ThreadVaultAppModel(database: db)
        reloaded.reload()
        #expect(reloaded.starredIDs.contains(ConversationID(conversationID)))
        #expect(reloaded.savedFilters.contains { $0.name == "Exports forever" })
    }

    @Test("preview model seeds a saved filter")
    @MainActor
    func previewSavedFilter() {
        let model = ThreadVaultAppModel.preview()
        #expect(model.savedFilters.count == 1)
        #expect(model.savedFilters[0].name == "My Exports")
    }

    @Test("preview model can render markdown for selected conversation")
    @MainActor
    func previewMarkdownExport() throws {
        let model = ThreadVaultAppModel.preview()
        let row = try #require(model.selectedRow ?? model.rows.first)
        model.selectConversation(row.id)
        let markdown = MarkdownExporter.render(
            conversation: row.conversation,
            messages: model.messages
        )
        #expect(markdown.contains("# \(row.conversation.title)"))
        #expect(MarkdownExporter.suggestedFilename(for: row.conversation).hasSuffix(".md"))
    }

    @Test("preview model loads tool calls for codex thread")
    @MainActor
    func previewToolCalls() throws {
        let model = ThreadVaultAppModel.preview()
        let codex = try #require(model.rows.first { $0.conversation.provider == .codex })
        #expect(codex.toolCallCount == 1)
        model.selectConversation(codex.id)
        let assistant = try #require(model.messages.first { $0.role == .assistant })
        let tools = model.toolCalls(for: assistant.id)
        #expect(tools.count == 1)
        #expect(tools[0].toolName == "Bash")
    }

    @Test("preview model loads attachments for ChatGPT export thread")
    @MainActor
    func previewAttachments() throws {
        let model = ThreadVaultAppModel.preview()
        let export = try #require(model.rows.first { $0.conversation.provider == .chatgpt })
        #expect(export.attachmentCount == 1)
        model.selectConversation(export.id)
        #expect(model.conversationAttachments.count == 1)
        #expect(model.conversationAttachments[0].filename == "brief.txt")
        let user = try #require(model.messages.first { $0.role == .user })
        #expect(model.attachments(for: user.id).count == 1)
    }

    @Test("preview model loads code artifacts for codex thread")
    @MainActor
    func previewCodeArtifacts() throws {
        let model = ThreadVaultAppModel.preview()
        let codex = try #require(model.rows.first { $0.conversation.provider == .codex })
        #expect(codex.codeArtifactCount == 1)
        model.selectConversation(codex.id)
        let assistant = try #require(model.messages.first { $0.role == .assistant })
        let artifacts = model.codeArtifacts(for: assistant.id)
        #expect(artifacts.count == 1)
        #expect(artifacts[0].filePath == "Sources/Example.swift")
        #expect(artifacts[0].unifiedDiff?.contains("+    let value = 2") == true)
    }

    @Test("registry gates continue by provider")
    func continueCapability() {
        let registry = AdapterRegistry()
        #expect(registry.canContinue(provider: .codex))
        #expect(registry.canContinue(provider: .claudeCode))
        #expect(registry.canContinue(provider: .geminiCLI))
        #expect(registry.canContinue(provider: .ollama))
        #expect(!registry.canContinue(provider: .chatgpt))
        #expect(!registry.canContinue(provider: .claude))
    }

    @Test("registry gates openOriginal by provider")
    func openOriginalCapability() {
        let registry = AdapterRegistry()
        #expect(registry.canOpenOriginal(provider: .chatgpt))
        #expect(registry.canOpenOriginal(provider: .claude))
        #expect(registry.canOpenOriginal(provider: .gemini))
        #expect(!registry.canOpenOriginal(provider: .codex))
        #expect(!registry.canOpenOriginal(provider: .ollama))
    }

    @Test("preview model exposes openOriginal only on export rows")
    @MainActor
    func previewOpenOriginalFlags() {
        let model = ThreadVaultAppModel.preview()
        let byProvider = Dictionary(uniqueKeysWithValues: model.rows.map {
            ($0.conversation.provider, $0.canOpenOriginal)
        })
        #expect(byProvider[.chatgpt] == true)
        #expect(byProvider[.codex] == false)
        #expect(byProvider[.ollama] == false)
    }

    @Test("preview model exposes continue only on capable rows")
    @MainActor
    func previewContinueFlags() {
        let model = ThreadVaultAppModel.preview()
        let byProvider = Dictionary(uniqueKeysWithValues: model.rows.map {
            ($0.conversation.provider, $0.canContinue)
        })
        #expect(byProvider[.codex] == true)
        #expect(byProvider[.ollama] == true)
        #expect(byProvider[.chatgpt] == false)
    }

    @Test("live temporary database loads seeded conversations")
    @MainActor
    func liveDatabaseReload() throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_100)
        try db.dbPool.write { database in
            try ConversationStore.upsert(
                ConversationRecord(
                    id: conversationID.uuidString,
                    provider: "codex",
                    title: "From disk",
                    createdAt: now,
                    updatedAt: now,
                    importMethod: "localSession",
                    rawContentHash: String(repeating: "9", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
            try MessageStore.upsert(
                MessageRecord(
                    id: UUID().uuidString,
                    conversationID: conversationID.uuidString,
                    provider: "codex",
                    role: "user",
                    contentMarkdown: "hi",
                    conversationTitle: "From disk",
                    createdAt: now,
                    sequenceNumber: 0,
                    contentHash: String(repeating: "8", count: 64)
                ),
                db: database,
                crypto: db.crypto
            )
        }

        let model = ThreadVaultAppModel(database: db)
        model.reload()

        #expect(model.isLiveLibrary)
        #expect(model.rows.count == 1)
        #expect(model.rows[0].conversation.title == "From disk")
        #expect(model.rows[0].messageCount == 1)
        #expect(model.messages.count == 1)
    }

    @Test("quarantine rows load and dismiss from live database")
    @MainActor
    func quarantineBrowser() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let sealed = try ImportQuarantineRecord(
            adapterID: "Codex",
            sourceFile: "/tmp/rollout.jsonl",
            sourceLineNumber: 3,
            error: "invalid JSONL line",
            rawBytes: Data(#"{bad"#.utf8)
        ).sealed(using: db.crypto)
        try await db.dbPool.write { try sealed.insert($0) }

        let model = ThreadVaultAppModel(database: db)
        model.reload()
        #expect(model.quarantineCount == 1)
        #expect(model.quarantineRows.count == 1)
        #expect(model.quarantineRows[0].adapterID == "Codex")
        #expect(model.quarantineRows[0].rawPreview.contains("bad"))

        model.selectedSidebar = .quarantine
        model.selectQuarantine(model.quarantineRows[0].id)
        #expect(model.selectedQuarantineRow?.error == "invalid JSONL line")

        await model.dismissQuarantine(id: sealed.id)
        #expect(model.quarantineRows.isEmpty)
        #expect(model.quarantineCount == 0)
        #expect(model.selectedQuarantineID == nil)
    }

    @Test("preview model seeds a quarantine row")
    @MainActor
    func previewQuarantine() {
        let model = ThreadVaultAppModel.preview()
        #expect(model.quarantineCount == 1)
        #expect(model.quarantineRows.count == 1)
        #expect(model.selectedQuarantineID != nil)
    }

    @Test("import center lists bulk-import adapters")
    @MainActor
    func importCenterListsAdapters() async throws {
        let model = ThreadVaultAppModel.preview()
        await model.refreshImportDiscoveries()
        let ids = Set(model.importAdapters.map(\.adapterID))
        #expect(ids.contains("Codex"))
        #expect(ids.contains("ClaudeCode"))
        #expect(ids.contains("GeminiCLI"))
        #expect(ids.contains("CursorLegacy"))
        #expect(ids.contains("Kimi"))
        #expect(ids.contains("AntigravityLegacy"))
        #expect(ids.contains("ChatGPTExport"))
        #expect(ids.contains("KimiExport"))
        #expect(!ids.contains("Ollama"))
        #expect(!model.isLiveLibrary)

        let chatgpt = try #require(model.importAdapters.first { $0.adapterID == "ChatGPTExport" })
        #expect(chatgpt.requiresExportFolder)
        let codex = try #require(model.importAdapters.first { $0.adapterID == "Codex" })
        #expect(!codex.requiresExportFolder)
    }

    @Test("export folder binding configures ChatGPT discover")
    @MainActor
    func exportFolderBinding() async throws {
        let database = try AppDatabase.openTemporary()
        let model = ThreadVaultAppModel(database: database)
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Synthetic/ChatGPT/branching.json")

        await model.refreshImportDiscoveries()
        let before = try #require(model.importAdapters.first { $0.adapterID == "ChatGPTExport" })
        #expect(before.requiresExportFolder)
        #expect(before.exportFolderPath == nil)
        #expect(before.discoveredCount == nil)

        // Export roots may be a folder or a conversations JSON file.
        model.setExportRoot(adapterID: "ChatGPTExport", url: fixture)
        await model.refreshImportDiscoveries()
        let after = try #require(model.importAdapters.first { $0.adapterID == "ChatGPTExport" })
        #expect(after.exportFolderPath == fixture.path)
        #expect((after.discoveredCount ?? 0) >= 1)

        await model.runImport(adapterID: "ChatGPTExport")
        #expect(model.importBanner?.contains("ChatGPT") == true)
        #expect(!model.rows.isEmpty)
    }

    @Test("continue stream reducer accumulates deltas and completes")
    func continueStreamReducer() {
        let conversationID = ConversationID()
        var state = ContinueStreamState(
            messages: [
                Message(
                    conversationID: conversationID,
                    role: .user,
                    contentMarkdown: "hi",
                    createdAt: Date(),
                    sequenceNumber: 0,
                    contentHash: ContentHasher.hashMessage(role: .user, text: "hi", externalID: nil)
                ),
            ],
            nextSequence: 1
        )

        ContinueStreamReducer.apply(.thinkingDelta("think "), to: &state)
        ContinueStreamReducer.apply(.thinkingDelta("more"), to: &state)
        ContinueStreamReducer.apply(.textDelta("Hel"), to: &state)
        ContinueStreamReducer.apply(.textDelta("lo"), to: &state)
        ContinueStreamReducer.apply(
            .messageCompleted(role: .assistant, contentMarkdown: "Hello", rawJSON: nil),
            to: &state
        )
        ContinueStreamReducer.apply(.finished(reason: "stop"), to: &state)

        #expect(state.didFinish)
        #expect(state.messages.count == 3)
        #expect(state.messages.contains { $0.role == .thinking && $0.contentMarkdown == "think more" })
        #expect(state.messages.contains { $0.role == .assistant && $0.contentMarkdown == "Hello" })
    }

    @Test("sendContinue streams scripted adapter into timeline and DB")
    @MainActor
    func sendContinuePersists() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let conversationID = ConversationID()
        let now = Date(timeIntervalSince1970: 1_800_000_200)
        let conversation = Conversation(
            id: conversationID,
            provider: .codex,
            externalID: "sess-continue",
            title: "Continue me",
            createdAt: now,
            updatedAt: now,
            model: "gpt-5",
            sourceLocator: SourceLocator(
                provider: .codex,
                externalConversationID: "sess-continue",
                sessionID: "sess-continue"
            ),
            importMethod: .localSession,
            rawContentHash: ContentHash(String(repeating: "7", count: 64))
        )
        _ = try await db.dbPool.write { database in
            try ConversationStore.upsert(
                DomainRecordMapper.conversationRecord(from: conversation),
                db: database,
                crypto: db.crypto
            )
        }

        let registry = AdapterRegistry(adapters: [ScriptedContinueAdapter()])
        let model = ThreadVaultAppModel(database: db, registry: registry)
        model.reload()
        #expect(model.rows.count == 1)
        model.selectConversation(conversationID)
        model.draftPrompt = "ping"
        #expect(model.selectedRow?.canContinue == true)

        await model.sendContinueAndWait()

        #expect(!model.isContinuing)
        #expect(model.messages.contains { $0.role == .user && $0.contentMarkdown == "ping" })
        #expect(model.messages.contains { $0.role == .assistant && $0.contentMarkdown.contains("pong") })
        #expect(model.continueStatus == "Finished" || model.continueStatus?.contains("Finished") == true)

        let stored = try await db.dbPool.read { database in
            try MessageStore.fetch(
                conversationID: conversationID.rawValue.uuidString,
                db: database,
                crypto: db.crypto
            )
        }
        #expect(stored.count >= 2)
        #expect(stored.contains { $0.role == "user" && $0.contentMarkdown == "ping" })
        #expect(stored.contains { $0.role == "assistant" && $0.contentMarkdown.contains("pong") })
    }
}

private func projectRow(_ workspacePath: String) -> ConversationRow {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    return ConversationRow(
        conversation: Conversation(
            id: ConversationID(),
            provider: .codex,
            title: "In \(workspacePath)",
            createdAt: now,
            updatedAt: now,
            workspacePath: workspacePath,
            sourceLocator: SourceLocator(provider: .codex),
            importMethod: .localSession,
            rawContentHash: ContentHash(String(repeating: "f", count: 64))
        ),
        messageCount: 1,
        canContinue: false
    )
}

private struct ScriptedContinueAdapter: ConversationAdapter {
    let identifier = "Codex"
    let displayName = "Scripted Continue"
    let capabilities: AdapterCapabilities = [.continueConversation, .streaming]

    func continueConversation(
        locator _: SourceLocator,
        prompt _: OutgoingPrompt
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("po"))
            continuation.yield(.textDelta("ng"))
            continuation.yield(
                .messageCompleted(role: .assistant, contentMarkdown: "pong", rawJSON: nil)
            )
            continuation.yield(.finished(reason: nil))
            continuation.finish()
        }
    }
}
