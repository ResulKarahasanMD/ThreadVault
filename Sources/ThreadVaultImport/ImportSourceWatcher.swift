import AdapterCore
import Foundation
import ThreadVaultAdapters
import ThreadVaultCrypto
import ThreadVaultStorage

private let logger = VaultLog.importPipeline

public struct ImportWatchEvent: Sendable, Hashable {
    public var adapterID: String
    public var paths: [URL]
    public var progress: ImportProgress

    public init(adapterID: String, paths: [URL], progress: ImportProgress) {
        self.adapterID = adapterID
        self.paths = paths
        self.progress = progress
    }
}

/// Watches adapter-declared roots via FSEvents, debounces 2s, runs incremental imports.
public actor ImportSourceWatcher {
    public let database: AppDatabase
    public let debounceNanoseconds: UInt64

    private var adapters: [any ConversationAdapter]
    private let coordinator: ImportCoordinator
    private var debouncer: PathChangeDebouncer?
    private var monitor: FSEventDirectoryMonitor?
    private var isRunning = false

    public private(set) var lastEvents: [ImportWatchEvent] = []

    public init(
        database: AppDatabase,
        adapters: [any ConversationAdapter],
        debounceNanoseconds: UInt64 = 2_000_000_000,
        coordinator: ImportCoordinator? = nil
    ) {
        self.database = database
        self.adapters = adapters
        self.debounceNanoseconds = debounceNanoseconds
        self.coordinator = coordinator ?? ImportCoordinator(database: database)
    }

    public var watchedRoots: [URL] {
        Array(
            Set(
                adapters
                    .filter { $0.capabilities.contains(.liveWatch) }
                    .flatMap(\.watchedPathPrefixes)
                    .map(\.standardizedFileURL)
            )
        ).sorted { $0.path < $1.path }
    }

    public func updateAdapters(_ adapters: [any ConversationAdapter]) async throws {
        self.adapters = adapters
        if isRunning {
            try await restartMonitor()
        }
    }

    public func start() async throws {
        guard !isRunning else { return }
        isRunning = true

        let debouncer = PathChangeDebouncer(intervalNanoseconds: debounceNanoseconds) { paths in
            await self.handleDebouncedPaths(paths)
        }
        self.debouncer = debouncer

        try await restartMonitor()
    }

    public func stop() async {
        isRunning = false
        monitor?.stop()
        monitor = nil
        await debouncer?.cancel()
        debouncer = nil
    }

    /// Test / CLI hook: inject path changes without FSEvents.
    public func ingestForTesting(_ paths: [URL]) async {
        await debouncer?.note(paths: paths)
    }

    /// Test hook: flush debounce immediately.
    public func flushDebounceForTesting() async {
        await debouncer?.flushNow()
    }

    // MARK: - Private

    private func restartMonitor() async throws {
        monitor?.stop()
        monitor = nil

        let roots = watchedRoots
        guard !roots.isEmpty else { return }

        for root in roots {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        let monitor = FSEventDirectoryMonitor(roots: roots, latencySeconds: 0.25) { paths in
            Task { await self.notePaths(paths) }
        }
        self.monitor = monitor
        try monitor.start()
    }

    private func notePaths(_ paths: [URL]) async {
        await debouncer?.note(paths: paths)
    }

    private func handleDebouncedPaths(_ paths: [URL]) async {
        let matched = AdapterPathRouter.matchingAdapters(paths: paths, adapters: adapters)
        guard !matched.isEmpty else {
            logger.debug("FSEvents paths matched no liveWatch adapter")
            return
        }

        var events: [ImportWatchEvent] = []
        for adapter in matched {
            let filtered = AdapterPathRouter.filteredPaths(paths: paths, for: adapter)
            // Do not log path contents that might include user project names beyond roots —
            // only adapter id and counts.
            logger.info("Incremental import for \(adapter.identifier, privacy: .public) paths=\(filtered.count, privacy: .public)")
            do {
                let progress = try await coordinator.run(adapter: adapter)
                events.append(
                    ImportWatchEvent(adapterID: adapter.identifier, paths: filtered, progress: progress)
                )
            } catch {
                logger.error("Incremental import failed for \(adapter.identifier, privacy: .public)")
            }
        }
        lastEvents = events
    }
}
