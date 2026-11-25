import AdapterCore
import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Cursor Agent transcripts under `~/.cursor/projects/*/agent-transcripts/**/*.jsonl`.
///
/// The opaque `store.db` chat format is documented but not parsed in this slice ("legacy" name
/// kept for registry stability). Continue uses `cursor-agent --resume`.
public struct CursorLegacySource: ConversationAdapter {
    public let identifier = "CursorLegacy"
    public let displayName = "Cursor Agent"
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
                home.appendingPathComponent(".cursor/projects", isDirectory: true),
            ]
        }
        self.cliExecutable = cliExecutable
    }

    public var watchedPathPrefixes: [URL] { searchRoots }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectTranscripts(in: searchRoots)
        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: url.deletingPathExtension().lastPathComponent,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
    }

    /// Prefer `…/agent-transcripts/**/*.jsonl`; fixture dirs accept any `.jsonl`.
    public static func collectTranscripts(in roots: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if root.pathExtension == "jsonl" {
                    files.append(root)
                }
                continue
            }

            let isLiveProjectsTree = root.path.contains("/.cursor/projects")
            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                while let next = enumerator.nextObject() as? URL {
                    guard next.pathExtension == "jsonl" else { continue }
                    if isLiveProjectsTree {
                        if next.path.contains("/agent-transcripts/") {
                            files.append(next)
                        }
                    } else {
                        files.append(next)
                    }
                }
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
                        let parsed = CursorAgentTranscriptParser.parseJSONL(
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
                        name: "cursor-agent",
                        override: self.cliExecutable
                    )
                    var arguments = [
                        "--resume", sessionID,
                        "--print",
                        "--output-format", "stream-json",
                    ]
                    if let model = prompt.model, !model.isEmpty {
                        arguments += ["--model", model]
                    }
                    arguments.append(prompt.text)
                    let request = ProcessRequest(
                        executable: executable,
                        arguments: arguments,
                        workingDirectory: prompt.workingDirectory
                            ?? locator.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                        extraEnvironment: self.cliExecutable == nil
                            ? [:]
                            : ["THREADVAULT_FAKE_STREAM": "cursor"],
                        outputMode: .ndjson
                    )
                    for try await event in CLIContinueBridge.run(
                        request: request,
                        mapper: CursorAgentStreamMapper()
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

/// Best-effort mapper for `cursor-agent --output-format stream-json` (shape may drift).
public struct CursorAgentStreamMapper: CLIStreamMapper {
    public init() {}

    public func mapJSON(_ data: Data) -> [LiveConversationEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let type = (object["type"] as? String) ?? (object["event"] as? String) ?? ""
        switch type {
        case "text", "assistant", "content_block_delta", "message.delta":
            if let delta = (object["delta"] as? String)
                ?? (object["text"] as? String)
                ?? ((object["delta"] as? [String: Any])?["text"] as? String)
            {
                return delta.isEmpty ? [] : [.textDelta(delta)]
            }
        case "result", "message_stop", "done":
            return [.finished(reason: type)]
        default:
            if let text = object["text"] as? String, !text.isEmpty {
                return [.textDelta(text)]
            }
        }
        return []
    }
}
