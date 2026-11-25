import AdapterCore
import AppKit
import Foundation
import ThreadVaultDomain

/// Official Claude.ai account export — linear chat_messages, openOriginal only.
public struct ClaudeExportSource: ConversationAdapter {
    public let identifier = "ClaudeExport"
    public let displayName = "Claude Export"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .openOriginal,
        .attachments,
    ]

    public var searchRoots: [URL]

    public init(searchRoots: [URL] = []) {
        self.searchRoots = searchRoots
    }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectExportFiles(in: searchRoots)
        return files.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: url.deletingLastPathComponent().lastPathComponent,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
    }

    private static func collectExportFiles(in roots: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default
        let interestingNames: Set<String> = ["conversations.json", "conversations.jsonl"]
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
                        if interestingNames.contains(next.lastPathComponent)
                            || next.pathExtension.lowercased() == "json"
                        {
                            // Prefer conversations.json; still accept explicit json files under root.
                            if interestingNames.contains(next.lastPathComponent)
                                || next.deletingLastPathComponent().path == root.path
                            {
                                files.append(next)
                            }
                        }
                    }
                }
            } else if root.pathExtension.lowercased() == "json" {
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
                        let parsed = ClaudeExportParser.parseExportJSON(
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

    public func openOriginal(locator: SourceLocator) async throws {
        try require(.openOriginal, operation: "openOriginal")
        let url = locator.originalURL
            ?? (locator.externalConversationID ?? locator.sessionID).flatMap {
                URL(string: "https://claude.ai/chat/\($0)")
            }
        guard let url else {
            throw AdapterError.invalidLocator("missing Claude conversation id")
        }
        if !NSWorkspace.shared.open(url) {
            throw AdapterError.unavailable(reason: "NSWorkspace failed to open Claude URL")
        }
    }
}
