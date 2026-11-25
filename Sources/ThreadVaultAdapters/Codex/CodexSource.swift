import AdapterCore
import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Local Codex CLI rollouts under `~/.codex/sessions/**/rollout-*.jsonl`.
public struct CodexSource: ConversationAdapter {
    public let identifier = "Codex"
    public let displayName = "Codex CLI"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .incrementalImport,
        .liveWatch,
        .toolCalls,
        .continueConversation,
        .streaming,
    ]

    public var searchRoots: [URL]
    /// Absolute CLI path override (tests inject `Fixtures/Process/fake-cli`).
    public var cliExecutable: URL?

    public init(searchRoots: [URL]? = nil, cliExecutable: URL? = nil) {
        if let searchRoots {
            self.searchRoots = searchRoots
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.searchRoots = [
                home.appendingPathComponent(".codex/sessions", isDirectory: true),
            ]
        }
        self.cliExecutable = cliExecutable
    }

    public var watchedPathPrefixes: [URL] { searchRoots }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectRollouts(in: searchRoots)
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

    private static func collectRollouts(in roots: [URL]) -> [URL] {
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
                        let name = next.lastPathComponent
                        if name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") {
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
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try self.require(.bulkImport, operation: "importChanges")
                    let sources = try await self.discoverSources()
                    let cursor = since?.cursor
                    for source in sources {
                        if let cursor, source.sourceKey <= cursor { continue }
                        guard let path = source.path else { continue }
                        let data = try Data(contentsOf: path)
                        let parsed = CodexRolloutParser.parseJSONL(
                            data: data,
                            sourceFile: path.path,
                            adapterID: self.identifier
                        )
                        for event in parsed.events {
                            continuation.yield(event)
                        }
                        continuation.yield(
                            .checkpoint(
                                ImportCheckpoint(
                                    adapterID: self.identifier,
                                    sourceKey: source.sourceKey,
                                    cursor: source.sourceKey,
                                    lastRunAt: Date()
                                )
                            )
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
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
                        name: "codex",
                        override: self.cliExecutable
                    )
                    var arguments = ["exec", "resume", "--json", sessionID, prompt.text]
                    if let model = prompt.model, !model.isEmpty {
                        arguments.insert(contentsOf: ["-m", model], at: 2)
                    }
                    let cwd = prompt.workingDirectory
                        ?? locator.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    let request = ProcessRequest(
                        executable: executable,
                        arguments: arguments,
                        workingDirectory: cwd,
                        extraEnvironment: self.cliExecutable == nil ? [:] : ["THREADVAULT_FAKE_STREAM": "codex"],
                        outputMode: .ndjson
                    )
                    for try await event in CLIContinueBridge.run(
                        request: request,
                        mapper: CodexJSONLStreamMapper()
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
