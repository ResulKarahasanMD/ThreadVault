import AdapterCore
import AppKit
import Foundation
import ThreadVaultDomain

/// Google Takeout “Gemini Apps” My Activity — JSON preferred, HTML best-effort.
public struct GeminiTakeoutSource: ConversationAdapter {
    public let identifier = "GeminiTakeout"
    public let displayName = "Gemini Takeout"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .openOriginal,
    ]

    public var searchRoots: [URL]

    public init(searchRoots: [URL] = []) {
        self.searchRoots = searchRoots
    }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let files = Self.collectActivityFiles(in: searchRoots)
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

    private static func collectActivityFiles(in roots: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default
        let interesting: Set<String> = ["myactivity.json", "myactivity.html"]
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
                        let name = next.lastPathComponent.lowercased()
                        if interesting.contains(name) {
                            files.append(next)
                        }
                    }
                }
            } else {
                let name = root.lastPathComponent.lowercased()
                if interesting.contains(name)
                    || root.pathExtension.lowercased() == "json"
                    || root.pathExtension.lowercased() == "html"
                {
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
                    let sources = try await self.discoverSources()
                    let cursor = since?.cursor
                    for source in sources {
                        if let cursor, source.sourceKey <= cursor { continue }
                        guard let path = source.path else { continue }
                        let data = try Data(contentsOf: path)
                        let name = path.lastPathComponent.lowercased()
                        if name.hasSuffix(".html") {
                            for event in GeminiTakeoutParser.parseMyActivityHTML(
                                data: data,
                                sourceFile: path.path,
                                adapterID: self.identifier
                            ) {
                                continuation.yield(event)
                            }
                        } else {
                            let parsed = GeminiTakeoutParser.parseMyActivityJSON(
                                data: data,
                                sourceFile: path.path,
                                adapterID: self.identifier
                            )
                            for event in parsed.events {
                                continuation.yield(event)
                            }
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
        guard let url = locator.originalURL
            ?? locator.externalConversationID.flatMap({
                URL(string: "https://gemini.google.com/app/\($0)")
            })
        else {
            throw AdapterError.invalidLocator("missing Gemini activity URL")
        }
        if !NSWorkspace.shared.open(url) {
            throw AdapterError.unavailable(reason: "NSWorkspace failed to open Gemini URL")
        }
    }
}
