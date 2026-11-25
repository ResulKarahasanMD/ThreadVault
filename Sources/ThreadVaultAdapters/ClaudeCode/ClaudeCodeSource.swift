import AdapterCore
import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Local Claude Code sessions under `~/.claude/projects/**/<session-uuid>.jsonl`.
public struct ClaudeCodeSource: ConversationAdapter {
    public let identifier = "ClaudeCode"
    public let displayName = "Claude Code"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .incrementalImport,
        .liveWatch,
        .toolCalls,
        .continueConversation,
        .streaming,
    ]

    public var searchRoots: [URL]
    public var cliExecutable: URL?

    public init(searchRoots: [URL]? = nil, cliExecutable: URL? = nil) {
        if let searchRoots {
            self.searchRoots = searchRoots
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.searchRoots = [
                home.appendingPathComponent(".claude/projects", isDirectory: true),
            ]
        }
        self.cliExecutable = cliExecutable
    }

    public var watchedPathPrefixes: [URL] { searchRoots }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectSessions(in: searchRoots)
        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: url.lastPathComponent,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
    }

    private static func collectSessions(in roots: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    while let next = enumerator.nextObject() as? URL {
                        if next.pathExtension == "jsonl" {
                            files.append(next)
                        }
                    }
                }
            } else if root.pathExtension == "jsonl" {
                files.append(root)
            }
        }
        return Array(Set(files.map(\.standardizedFileURL))).sorted { $0.path < $1.path }
    }

    public func importChanges(since: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        let cursor = since?.cursor
        return eventStream {
            try await self.discoverSources().filter { source in
                if let cursor, source.sourceKey <= cursor { return false }
                return true
            }
        }
    }

    public func importSources(_ sources: [DiscoveredSource]) -> AsyncThrowingStream<NormalizedEvent, Error>? {
        eventStream { sources }
    }

    /// Pull-based: one session file is parsed per consumer demand (see SourceEventPump).
    private func eventStream(
        _ sources: @escaping SourceEventPump.Discover
    ) -> AsyncThrowingStream<NormalizedEvent, Error> {
        let adapterID = identifier
        return SourceEventPump(
            discover: {
                try self.require(.bulkImport, operation: "importChanges")
                return try await sources()
            },
            load: { source in
                guard let path = source.path else { return [] }
                let data = try Data(contentsOf: path)
                var events = ClaudeCodeSessionParser.parseJSONL(
                    data: data,
                    sourceFile: path.path,
                    adapterID: adapterID
                ).events
                events.append(
                    .checkpoint(
                        ImportCheckpoint(
                            adapterID: adapterID,
                            sourceKey: source.sourceKey,
                            cursor: source.sourceKey,
                            lastRunAt: Date()
                        )
                    )
                )
                return events
            }
        ).stream()
    }

    public func continueConversation(
        locator: SourceLocator,
        prompt: OutgoingPrompt
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try self.require(.continueConversation, operation: "continueConversation")
                    let sessionID = try CLIContinueBridge.resolveSessionID(from: locator)
                    let executable = try CLIContinueBridge.resolveExecutable(
                        name: "claude",
                        override: self.cliExecutable
                    )
                    let arguments = [
                        "--resume", sessionID,
                        "-p", prompt.text,
                        "--output-format", "stream-json",
                    ]
                    let cwd = prompt.workingDirectory
                        ?? locator.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    let request = ProcessRequest(
                        executable: executable,
                        arguments: arguments,
                        workingDirectory: cwd,
                        extraEnvironment: self.cliExecutable == nil ? [:] : ["THREADVAULT_FAKE_STREAM": "claude"],
                        outputMode: .ndjson
                    )
                    for try await event in CLIContinueBridge.run(
                        request: request,
                        mapper: ClaudeStreamJSONMapper()
                    ) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}
