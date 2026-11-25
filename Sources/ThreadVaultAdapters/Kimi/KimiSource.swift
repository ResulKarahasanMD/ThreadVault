import AdapterCore
import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Kimi Code sessions under `~/.kimi-code/sessions/**/agents/*/wire.jsonl`.
///
/// Continue via `kimi --session <id> -p <prompt> --output-format stream-json`.
public struct KimiSource: ConversationAdapter {
    public let identifier = "Kimi"
    public let displayName = "Kimi"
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
                home.appendingPathComponent(".kimi-code/sessions", isDirectory: true),
            ]
        }
        self.cliExecutable = cliExecutable
    }

    public var watchedPathPrefixes: [URL] { searchRoots }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectWires(in: searchRoots)
        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let sessionID = KimiWireParser.sessionIDFromPath(url.path) ?? url.lastPathComponent
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: sessionID,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
    }

    /// Prefer `…/agents/*/wire.jsonl`; fixture dirs accept any `wire.jsonl`.
    public static func collectWires(in roots: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if root.lastPathComponent == "wire.jsonl" || root.pathExtension == "jsonl" {
                    files.append(root)
                }
                continue
            }

            let isLiveSessionsTree = root.path.contains("/.kimi-code/sessions")
            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                while let next = enumerator.nextObject() as? URL {
                    guard next.lastPathComponent == "wire.jsonl" else { continue }
                    if isLiveSessionsTree {
                        if next.path.contains("/agents/") {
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
                        let parsed = KimiWireParser.parseJSONL(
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
                        name: "kimi",
                        override: self.cliExecutable
                    )
                    var arguments = [
                        "--session", sessionID,
                        "--prompt", prompt.text,
                        "--output-format", "stream-json",
                    ]
                    if let model = prompt.model, !model.isEmpty {
                        arguments.insert(contentsOf: ["--model", model], at: 2)
                    }
                    let request = ProcessRequest(
                        executable: executable,
                        arguments: arguments,
                        workingDirectory: prompt.workingDirectory
                            ?? locator.workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                        extraEnvironment: self.cliExecutable == nil
                            ? [:]
                            : ["THREADVAULT_FAKE_STREAM": "kimi"],
                        outputMode: .ndjson
                    )
                    for try await event in CLIContinueBridge.run(
                        request: request,
                        mapper: KimiStreamJSONMapper()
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

/// Best-effort mapper for `kimi --output-format stream-json` (`PromptJsonWriter` lines).
public struct KimiStreamJSONMapper: CLIStreamMapper {
    public init() {}

    public func mapJSON(_ data: Data) -> [LiveConversationEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let role = (object["role"] as? String) ?? ""
        let type = (object["type"] as? String) ?? ""

        if role == "meta" || type.hasPrefix("turn.") {
            return []
        }

        if role == "assistant" {
            if let content = object["content"] as? String, !content.isEmpty {
                return [.textDelta(content)]
            }
            if let parts = object["content"] as? [[String: Any]] {
                let text = parts.compactMap { part -> String? in
                    guard (part["type"] as? String) == "text" else { return nil }
                    return part["text"] as? String
                }.joined()
                return text.isEmpty ? [] : [.textDelta(text)]
            }
        }

        if let delta = (object["delta"] as? String)
            ?? (object["text"] as? String)
            ?? ((object["delta"] as? [String: Any])?["text"] as? String),
            !delta.isEmpty
        {
            return [.textDelta(delta)]
        }

        if type == "result" || type == "done" || type == "message_stop" {
            return [.finished(reason: type)]
        }

        return []
    }
}
