import AdapterCore
import Foundation
import Testing
import ThreadVaultDomain
import ThreadVaultImport
import ThreadVaultStorage

@Suite("ImportWatcherTests")
struct ImportWatcherTests {
    @Test("debouncer coalesces bursts into one flush")
    func debounceCoalesces() async throws {
        let counter = FlushCounter()
        let debouncer = PathChangeDebouncer(intervalNanoseconds: 50_000_000) { paths in
            await counter.add(paths.count)
        }

        let root = URL(fileURLWithPath: "/tmp/threadvault-watch-a")
        await debouncer.note(paths: [root.appendingPathComponent("1.jsonl")])
        await debouncer.note(paths: [root.appendingPathComponent("2.jsonl")])
        await debouncer.note(paths: [root.appendingPathComponent("3.jsonl")])

        try await Task.sleep(nanoseconds: 120_000_000)
        let count = await counter.value
        #expect(count == 3) // one flush containing 3 unique paths
        let flushes = await counter.flushCount
        #expect(flushes == 1)
    }

    @Test("router only matches liveWatch adapters for their roots")
    func routerFilters() {
        let rootA = URL(fileURLWithPath: "/tmp/tv-a")
        let rootB = URL(fileURLWithPath: "/tmp/tv-b")
        let watchable = WatchableAdapter(id: "A", roots: [rootA])
        let other = WatchableAdapter(id: "B", roots: [rootB])
        let readonly = ReadonlyAdapter()

        let matched = AdapterPathRouter.matchingAdapters(
            paths: [rootA.appendingPathComponent("session.jsonl")],
            adapters: [watchable, other, readonly]
        )
        #expect(matched.map(\.identifier) == ["A"])

        let filtered = AdapterPathRouter.filteredPaths(
            paths: [
                rootA.appendingPathComponent("x"),
                rootB.appendingPathComponent("y"),
            ],
            for: watchable
        )
        #expect(filtered.count == 1)
        #expect(filtered[0].path.contains("/tv-a/"))
    }

    @Test("watcher ingest triggers incremental import for matching adapter")
    func ingestTriggersImport() async throws {
        let db = try AppDatabase.openTemporary()
        defer { try? FileManager.default.removeItem(at: db.paths.rootDirectory) }

        let root = db.paths.rootDirectory.appendingPathComponent("watch-root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let adapter = ScriptedWatchAdapter(root: root)
        let watcher = ImportSourceWatcher(
            database: db,
            adapters: [adapter],
            debounceNanoseconds: 20_000_000
        )
        try await watcher.start()
        defer { Task { await watcher.stop() } }

        await watcher.ingestForTesting([root.appendingPathComponent("rollout.jsonl")])
        await watcher.flushDebounceForTesting()

        let events = await watcher.lastEvents
        #expect(events.count == 1)
        #expect(events[0].adapterID == "ScriptedWatch")
        #expect(events[0].progress.inserted >= 2)

        let messages = try await db.dbPool.read { try MessageRecord.fetchCount($0) }
        #expect(messages == 1)
    }

    @Test("FSEvents monitor observes a file create")
    func fseventsSmoke() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv-fs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let box = PathBox()
        let monitor = FSEventDirectoryMonitor(roots: [root], latencySeconds: 0.1) { paths in
            Task { await box.append(paths) }
        }
        try monitor.start()
        defer { monitor.stop() }

        let file = root.appendingPathComponent("probe.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        // Wait for FSEvents (bounded).
        var seen = false
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let paths = await box.paths
            if paths.contains(where: { $0.lastPathComponent == "probe.txt" || $0.path.hasPrefix(root.path) }) {
                seen = true
                break
            }
        }
        #expect(seen)
    }
}

// MARK: - Helpers

private actor FlushCounter {
    private(set) var value = 0
    private(set) var flushCount = 0

    func add(_ count: Int) {
        value += count
        flushCount += 1
    }
}

private actor PathBox {
    private(set) var paths: [URL] = []
    func append(_ urls: [URL]) { paths.append(contentsOf: urls) }
}

private struct WatchableAdapter: ConversationAdapter {
    let identifier: String
    let displayName: String
    let capabilities: AdapterCapabilities = [.liveWatch, .incrementalImport]
    let watchedPathPrefixes: [URL]

    init(id: String, roots: [URL]) {
        identifier = id
        displayName = id
        watchedPathPrefixes = roots
    }
}

private struct ReadonlyAdapter: ConversationAdapter {
    let identifier = "RO"
    let displayName = "RO"
    let capabilities: AdapterCapabilities = [.bulkImport]
}

private struct ScriptedWatchAdapter: ConversationAdapter {
    let identifier = "ScriptedWatch"
    let displayName = "Scripted Watch"
    let capabilities: AdapterCapabilities = [.liveWatch, .incrementalImport, .bulkImport]
    let watchedPathPrefixes: [URL]
    private let conversationID = ConversationID()

    init(root: URL) {
        watchedPathPrefixes = [root]
    }

    func discoverSources() async throws -> [DiscoveredSource] {
        [DiscoveredSource(sourceKey: "default", displayName: "default")]
    }

    func importChanges(since _: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        let conversationID = self.conversationID
        return AsyncThrowingStream { continuation in
            let conversation = Conversation(
                id: conversationID,
                provider: .codex,
                externalID: "watch-1",
                title: "Watched",
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                sourceLocator: SourceLocator(provider: .codex, sessionID: "watch-1"),
                importMethod: .localSession,
                rawContentHash: ContentHasher.hash("watch")
            )
            let message = Message(
                conversationID: conversationID,
                externalID: "m1",
                role: .user,
                contentMarkdown: "from watch",
                createdAt: Date(timeIntervalSince1970: 3),
                sequenceNumber: 0,
                contentHash: ContentHasher.hashMessage(
                    role: .user,
                    text: "from watch",
                    externalID: "m1"
                ),
                rawJSON: Data(#"{"id":"m1"}"#.utf8)
            )
            continuation.yield(.conversation(conversation))
            continuation.yield(.message(message))
            continuation.yield(
                .checkpoint(
                    ImportCheckpoint(adapterID: "ScriptedWatch", sourceKey: "default", cursor: "1")
                )
            )
            continuation.finish()
        }
    }
}
