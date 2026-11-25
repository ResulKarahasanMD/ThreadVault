import AdapterCore
import Foundation

/// Coalesces path-change bursts into a single flush after `intervalNanoseconds` (default 2s).
public actor PathChangeDebouncer {
    public let intervalNanoseconds: UInt64

    private var pendingPaths: Set<String> = []
    private var flushTask: Task<Void, Never>?
    private let onFlush: @Sendable ([URL]) async -> Void

    public init(
        intervalNanoseconds: UInt64 = 2_000_000_000,
        onFlush: @escaping @Sendable ([URL]) async -> Void
    ) {
        self.intervalNanoseconds = intervalNanoseconds
        self.onFlush = onFlush
    }

    public func note(paths: [URL]) {
        for path in paths {
            pendingPaths.insert(path.standardizedFileURL.path)
        }
        scheduleFlush()
    }

    public func flushNow() async {
        flushTask?.cancel()
        flushTask = nil
        await emitPending()
    }

    public func cancel() {
        flushTask?.cancel()
        flushTask = nil
        pendingPaths.removeAll()
    }

    private func scheduleFlush() {
        flushTask?.cancel()
        let interval = intervalNanoseconds
        flushTask = Task {
            do {
                try await Task.sleep(nanoseconds: interval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self.emitPending()
        }
    }

    private func emitPending() async {
        guard !pendingPaths.isEmpty else { return }
        let urls = pendingPaths.sorted().map { URL(fileURLWithPath: $0) }
        pendingPaths.removeAll()
        await onFlush(urls)
    }
}

/// Which adapters should react to a set of changed paths.
public enum AdapterPathRouter {
    public static func matchingAdapters(
        paths: [URL],
        adapters: [any ConversationAdapter]
    ) -> [any ConversationAdapter] {
        let standardizedPaths = paths.map { $0.standardizedFileURL.path }
        return adapters.filter { adapter in
            guard adapter.capabilities.contains(.liveWatch) else { return false }
            let roots = adapter.watchedPathPrefixes.map { $0.standardizedFileURL.path }
            guard !roots.isEmpty else { return false }
            return standardizedPaths.contains { changed in
                roots.contains { root in
                    path(changed, isUnder: root)
                }
            }
        }
    }

    /// Subset of `paths` that fall under the adapter's declared roots.
    public static func filteredPaths(
        paths: [URL],
        for adapter: any ConversationAdapter
    ) -> [URL] {
        let roots = adapter.watchedPathPrefixes.map { $0.standardizedFileURL.path }
        return paths.filter { pathURL in
            let changed = pathURL.standardizedFileURL.path
            return roots.contains { root in path(changed, isUnder: root) }
        }
    }

    private static func path(_ path: String, isUnder root: String) -> Bool {
        if path == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }
}
