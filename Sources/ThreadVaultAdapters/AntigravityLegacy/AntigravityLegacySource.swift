import AdapterCore
import Foundation
import ThreadVaultDomain

/// Antigravity (Google) cascade transcripts under `~/.gemini/antigravity*/brain/**/transcript.jsonl`.
///
/// Registry id remains `AntigravityLegacy` for stability. VS Code `state.vscdb` and
/// protobuf `conversations/*.db` are documented but not parsed.
public struct AntigravityLegacySource: ConversationAdapter {
    public let identifier = "AntigravityLegacy"
    public let displayName = "Antigravity"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .incrementalImport,
        .liveWatch,
        .toolCalls,
    ]

    public var searchRoots: [URL]

    public init(searchRoots: [URL]? = nil) {
        if let searchRoots {
            self.searchRoots = searchRoots
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let gemini = home.appendingPathComponent(".gemini", isDirectory: true)
            self.searchRoots = [
                gemini.appendingPathComponent("antigravity-ide", isDirectory: true),
                gemini.appendingPathComponent("antigravity", isDirectory: true),
            ]
        }
    }

    public var watchedPathPrefixes: [URL] { searchRoots }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectTranscripts(in: searchRoots)
        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let cascadeID = AntigravityTranscriptParser.cascadeIDFromPath(url.path)
                ?? url.deletingPathExtension().lastPathComponent
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: cascadeID,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
    }

    /// Prefer brain cascade transcripts; fixture roots may be a `brain/` tree or a single jsonl.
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

            // If root is itself a cascade dir with logs, pick preferred transcript.
            if let preferred = AntigravityTranscriptParser.preferredTranscript(in: root) {
                files.append(preferred)
                continue
            }

            let brainRoot: URL
            let nestedBrain = root.appendingPathComponent("brain", isDirectory: true)
            if fm.fileExists(atPath: nestedBrain.path) {
                brainRoot = nestedBrain
            } else if root.lastPathComponent == "brain" {
                brainRoot = root
            } else {
                brainRoot = root
            }

            if let enumerator = fm.enumerator(
                at: brainRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                while let next = enumerator.nextObject() as? URL {
                    var nextIsDir: ObjCBool = false
                    guard fm.fileExists(atPath: next.path, isDirectory: &nextIsDir), nextIsDir.boolValue else {
                        continue
                    }
                    // Cascade directories are UUID-named under brain/.
                    let name = next.lastPathComponent
                    guard name.count >= 32, name.contains("-") else { continue }
                    if let preferred = AntigravityTranscriptParser.preferredTranscript(in: next) {
                        files.append(preferred)
                    }
                }
            }
        }
        // Deduplicate by cascade id (prefer transcript.jsonl path over full).
        var byCascade: [String: URL] = [:]
        for url in files {
            let id = AntigravityTranscriptParser.cascadeIDFromPath(url.path) ?? url.path
            if let existing = byCascade[id] {
                if url.lastPathComponent == "transcript.jsonl" {
                    byCascade[id] = url
                } else if existing.lastPathComponent != "transcript.jsonl" {
                    byCascade[id] = url
                }
            } else {
                byCascade[id] = url
            }
        }
        return byCascade.values.sorted { $0.path < $1.path }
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
                        let parsed = AntigravityTranscriptParser.parseJSONL(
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
}
