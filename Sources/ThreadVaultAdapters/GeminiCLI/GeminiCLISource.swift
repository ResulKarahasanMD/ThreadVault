import AdapterCore
import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Local Gemini CLI sessions under `~/.gemini/tmp/<project-id>/chats/session-*.json(l)`.
public struct GeminiCLISource: ConversationAdapter {
    public let identifier = "GeminiCLI"
    public let displayName = "Gemini CLI"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .incrementalImport,
        .liveWatch,
        .toolCalls,
        .continueConversation,
        .streaming,
    ]

    public var searchRoots: [URL]
    public var projectsRegistryURL: URL?
    public var cliExecutable: URL?

    public init(
        searchRoots: [URL]? = nil,
        projectsRegistryURL: URL? = nil,
        cliExecutable: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let searchRoots {
            self.searchRoots = searchRoots
        } else {
            self.searchRoots = [
                home.appendingPathComponent(".gemini/tmp", isDirectory: true),
            ]
        }
        self.projectsRegistryURL = projectsRegistryURL
            ?? home.appendingPathComponent(".gemini/projects.json")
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
                        let name = next.lastPathComponent
                        let ext = next.pathExtension
                        if name.hasPrefix("session-"), ext == "json" || ext == "jsonl" {
                            files.append(next)
                        }
                    }
                }
            } else {
                let name = root.lastPathComponent
                let ext = root.pathExtension
                if name.hasPrefix("session-"), ext == "json" || ext == "jsonl" {
                    files.append(root)
                } else if ext == "json" || ext == "jsonl" {
                    // Fixture / --session-file style paths without prefix
                    files.append(root)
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
                    let workspaceByProjectID = Self.loadWorkspaceMap(from: self.projectsRegistryURL)
                    let sources = try await self.discoverSources()
                    let cursor = since?.cursor
                    for source in sources {
                        if let cursor, source.sourceKey <= cursor { continue }
                        guard let path = source.path else { continue }
                        let data = try Data(contentsOf: path)
                        let workspace = Self.workspacePath(
                            forSessionFile: path,
                            workspaceByProjectID: workspaceByProjectID
                        )
                        let parsed = GeminiCLISessionParser.parse(
                            data: data,
                            sourceFile: path.path,
                            adapterID: self.identifier,
                            workspacePath: workspace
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

    /// `projects.json` maps absolute workspace path → project short id.
    private static func loadWorkspaceMap(from url: URL?) -> [String: String] {
        guard let url,
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [String: String]
        else { return [:] }
        var inverted: [String: String] = [:]
        for (workspace, projectID) in projects {
            inverted[projectID] = workspace
        }
        return inverted
    }

    private static func workspacePath(
        forSessionFile path: URL,
        workspaceByProjectID: [String: String]
    ) -> String? {
        // …/tmp/<project-id>/chats/session-….jsonl
        let chatsDir = path.deletingLastPathComponent()
        let projectDir = chatsDir.deletingLastPathComponent()
        if chatsDir.lastPathComponent == "chats" {
            let projectID = projectDir.lastPathComponent
            if let mapped = workspaceByProjectID[projectID] {
                return mapped
            }
            let projectRootFile = projectDir.appendingPathComponent(".project_root")
            if let root = try? String(contentsOf: projectRootFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !root.isEmpty
            {
                return root
            }
        }
        return nil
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
                        name: "gemini",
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
                        extraEnvironment: self.cliExecutable == nil ? [:] : ["THREADVAULT_FAKE_STREAM": "gemini"],
                        outputMode: .ndjson
                    )
                    for try await event in CLIContinueBridge.run(
                        request: request,
                        mapper: GeminiStreamJSONMapper()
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
