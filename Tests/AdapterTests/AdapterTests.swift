import AdapterCore
import Foundation
import Testing
import ThreadVaultAdapters
import ThreadVaultDomain

@Suite("AdapterTests")
struct AdapterTests {
    @Test("registry lists all stubs")
    func registryHasStubs() {
        let registry = AdapterRegistry()
        #expect(registry.adapters.count == 11)
        #expect(registry.adapter(id: "Codex") != nil)
        #expect(registry.adapter(id: "ChatGPTExport") != nil)
        #expect(registry.adapter(id: "KimiExport") != nil)
    }

    @Test("implemented export adapters declare capabilities; others remain stubs")
    func stubsHaveNoCapabilities() {
        let registry = AdapterRegistry()
        for adapter in registry.adapters {
            switch adapter.identifier {
            case "ChatGPTExport":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.branching))
                #expect(!adapter.capabilities.contains(.continueConversation))
            case "ClaudeExport":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.openOriginal))
                #expect(!adapter.capabilities.contains(.continueConversation))
            case "GeminiTakeout":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.openOriginal))
                #expect(!adapter.capabilities.contains(.continueConversation))
            case "KimiExport":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(!adapter.capabilities.contains(.liveWatch))
                #expect(!adapter.capabilities.contains(.continueConversation))
            case "Codex":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
            case "ClaudeCode":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
            case "GeminiCLI":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
            case "Ollama":
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
                #expect(!adapter.capabilities.contains(.bulkImport))
                #expect(!adapter.capabilities.contains(.liveWatch))
            case "CursorLegacy":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
            case "Kimi":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(adapter.capabilities.contains(.continueConversation))
                #expect(adapter.capabilities.contains(.streaming))
            case "AntigravityLegacy":
                #expect(adapter.capabilities.contains(.bulkImport))
                #expect(adapter.capabilities.contains(.liveWatch))
                #expect(adapter.capabilities.contains(.toolCalls))
                #expect(!adapter.capabilities.contains(.continueConversation))
            default:
                #expect(adapter.capabilities.isEmpty)
            }
        }
        #expect(!registry.adapters(with: .continueConversation).isEmpty)
        #expect(!registry.watchedPathPrefixes.isEmpty) // local session adapters watch provider dirs
    }

    @Test("default importChanges throws unsupported for stubs")
    func defaultImportUnsupported() async throws {
        let adapter = EmptyCapabilitiesAdapter()
        var thrown: AdapterError?
        do {
            for try await _ in adapter.importChanges(since: ImportCheckpoint?.none) {
                Issue.record("stub should not emit events")
            }
        } catch let error as AdapterError {
            thrown = error
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(thrown == .unsupported(operation: "importChanges"))
    }

    @Test("default continueConversation throws unsupported")
    func defaultContinueUnsupported() async throws {
        let adapter = try #require(AdapterRegistry().adapter(id: "ChatGPTExport"))
        var thrown: AdapterError?
        do {
            for try await _ in adapter.continueConversation(
                locator: SourceLocator(provider: .chatgpt, externalConversationID: "x"),
                prompt: OutgoingPrompt(text: "hi")
            ) {
                Issue.record("read-only archive must not continue")
            }
        } catch let error as AdapterError {
            thrown = error
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(thrown == .unsupported(operation: "continueConversation"))
    }

    @Test("default openOriginal throws unsupported")
    func defaultOpenOriginalUnsupported() async throws {
        let adapter = EmptyCapabilitiesAdapter()
        do {
            try await adapter.openOriginal(locator: SourceLocator(provider: .unknown("x")))
            Issue.record("expected unsupported")
        } catch let error as AdapterError {
            #expect(error == .unsupported(operation: "openOriginal"))
        }
    }

    @Test("default discoverSources throws unsupported")
    func defaultDiscoverUnsupported() async throws {
        let adapter = EmptyCapabilitiesAdapter()
        do {
            _ = try await adapter.discoverSources()
            Issue.record("expected unsupported")
        } catch let error as AdapterError {
            #expect(error == .unsupported(operation: "discoverSources"))
        }
    }

    @Test("capable adapter can override defaults")
    func capableAdapterOverrides() async throws {
        let adapter = FakeImportAdapter()
        #expect(adapter.capabilities.contains(.bulkImport))
        let sources = try await adapter.discoverSources()
        #expect(sources.count == 1)

        var events: [NormalizedEvent] = []
        for try await event in adapter.importChanges(since: nil) {
            events.append(event)
        }
        #expect(events.count == 2)
        guard case .progress(let progress) = events.last else {
            Issue.record("expected trailing progress")
            return
        }
        #expect(progress.parsed == 1)
    }

    @Test("require() gates on capabilities")
    func requireGates() throws {
        let adapter = FakeImportAdapter()
        do {
            try adapter.require(.continueConversation, operation: "continue")
            Issue.record("expected unsupported")
        } catch let error as AdapterError {
            #expect(error == .unsupported(operation: "continue"))
        }
        try adapter.require(.bulkImport, operation: "import")
    }

    @Test("registry filters by capability")
    func registryFiltersCapability() {
        let fake = FakeImportAdapter()
        let registry = AdapterRegistry(adapters: [fake])
        #expect(registry.adapters(with: .bulkImport).count == 1)
        #expect(registry.adapters(with: .openOriginal).isEmpty)
    }

    @Test("localSessionAdapters require bulkImport and liveWatch")
    func localSessionAdapters() {
        let registry = AdapterRegistry()
        let ids = Set(registry.localSessionAdapters.map(\.identifier))
        #expect(ids.contains("Codex"))
        #expect(ids.contains("ClaudeCode"))
        #expect(ids.contains("GeminiCLI"))
        #expect(ids.contains("CursorLegacy"))
        #expect(ids.contains("Kimi"))
        #expect(ids.contains("AntigravityLegacy"))
        #expect(!ids.contains("ChatGPTExport"))
        #expect(!ids.contains("Ollama"))
    }

    @Test("export archive adapters need configured search roots")
    func exportArchiveAdapters() async throws {
        let registry = AdapterRegistry()
        let ids = Set(registry.exportArchiveAdapters.map(\.identifier))
        #expect(ids == Set(["ChatGPTExport", "ClaudeExport", "GeminiTakeout", "KimiExport"]))
        #expect(registry.isExportArchiveAdapter(id: "ChatGPTExport"))
        #expect(registry.isExportArchiveAdapter(id: "KimiExport"))
        #expect(!registry.isExportArchiveAdapter(id: "Codex"))
        #expect(!registry.isExportArchiveAdapter(id: "Kimi"))

        let empty = try #require(registry.exportAdapter(id: "ChatGPTExport", searchRoots: []))
        #expect(try await empty.discoverSources().isEmpty)

        let kimiEmpty = try #require(registry.exportAdapter(id: "KimiExport", searchRoots: []))
        #expect(try await kimiEmpty.discoverSources().isEmpty)

        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Synthetic/ChatGPT/branching.json")
        let configured = try #require(registry.exportAdapter(id: "ChatGPTExport", searchRoots: [fixture]))
        let sources = try await configured.discoverSources()
        #expect(sources.count == 1)
    }
}

/// Test double with bulk import only.
private struct FakeImportAdapter: ConversationAdapter {
    let identifier = "FakeImport"
    let displayName = "Fake Import"
    let capabilities: AdapterCapabilities = [.bulkImport]

    func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        return [
            DiscoveredSource(sourceKey: "fixture", displayName: "Fixture"),
        ]
    }

    func importChanges(since _: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.progress(ImportProgress(discovered: 1)))
            continuation.yield(.progress(ImportProgress(discovered: 1, parsed: 1)))
            continuation.finish()
        }
    }
}

/// Empty capabilities — exercises ConversationAdapter default unsupported paths.
private struct EmptyCapabilitiesAdapter: ConversationAdapter {
    let identifier = "EmptyStub"
    let displayName = "Empty Stub"
    let capabilities: AdapterCapabilities = []
}
