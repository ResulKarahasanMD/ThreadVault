import AdapterCore
import Foundation
import ThreadVaultDomain

/// Official `kimi export` ZIP (or unzipped folder): `manifest.json` + `agents/*/wire.jsonl`.
///
/// Layout verified against a live `kimi export` archive (2026-07-24, kimi-code 0.29.0,
/// wireProtocolVersion 1.4). Message bodies are never logged.
public struct KimiExportSource: ConversationAdapter {
    public let identifier = "KimiExport"
    public let displayName = "Kimi Export"
    public let capabilities: AdapterCapabilities = [
        .bulkImport,
        .toolCalls,
    ]

    public var searchRoots: [URL]

    public init(searchRoots: [URL] = []) {
        self.searchRoots = searchRoots
    }

    public var watchedPathPrefixes: [URL] { [] }

    public func discoverSources() async throws -> [DiscoveredSource] {
        try require(.bulkImport, operation: "discoverSources")
        let roots = Self.collectExportRoots(in: searchRoots)
        return roots.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let name = Self.displayName(for: url)
            return DiscoveredSource(
                sourceKey: url.path,
                displayName: name,
                path: url,
                lastModified: values?.contentModificationDate,
                estimatedBytes: Int64(values?.fileSize ?? 0)
            )
        }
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
                        let resolved = try KimiExportUnpacker.resolveWire(from: path)
                        defer { resolved.cleanup?() }
                        let data = try Data(contentsOf: resolved.wireURL)
                        let parsed = KimiWireParser.parseJSONL(
                            data: data,
                            sourceFile: resolved.wireURL.path,
                            adapterID: self.identifier,
                            importMethod: .exportArchive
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

    /// ZIP files and unzipped export folders under `roots`.
    public static func collectExportRoots(in roots: [URL]) -> [URL] {
        var found: [URL] = []
        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if root.pathExtension.lowercased() == "zip" {
                    found.append(root.standardizedFileURL)
                }
                continue
            }
            if isExportDirectory(root) {
                found.append(root.standardizedFileURL)
                continue
            }
            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                while let next = enumerator.nextObject() as? URL {
                    var childDir: ObjCBool = false
                    if fm.fileExists(atPath: next.path, isDirectory: &childDir), childDir.boolValue {
                        if isExportDirectory(next) {
                            found.append(next.standardizedFileURL)
                            enumerator.skipDescendants()
                        }
                    } else if next.pathExtension.lowercased() == "zip" {
                        found.append(next.standardizedFileURL)
                    }
                }
            }
        }
        return Array(Set(found)).sorted { $0.path < $1.path }
    }

    public static func isExportDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        let manifest = url.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifest.path) else { return false }
        return !collectWires(in: url).isEmpty
    }

    public static func collectWires(in exportRoot: URL) -> [URL] {
        var files: [URL] = []
        let agents = exportRoot.appendingPathComponent("agents", isDirectory: true)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: agents,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        while let next = enumerator.nextObject() as? URL {
            if next.lastPathComponent == "wire.jsonl" {
                files.append(next)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    private static func displayName(for url: URL) -> String {
        if url.pathExtension.lowercased() == "zip" {
            return url.deletingPathExtension().lastPathComponent
        }
        let manifest = url.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifest),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sessionID = object["sessionId"] as? String
        {
            return sessionID
        }
        return url.lastPathComponent
    }
}

enum KimiExportUnpacker {
    struct ResolvedWire {
        var wireURL: URL
        var cleanup: (() -> Void)?
    }

    static func resolveWire(from source: URL) throws -> ResolvedWire {
        if source.pathExtension.lowercased() == "zip" {
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("threadvault-kimi-export-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            try unzip(source, into: dest)
            let wire = KimiExportSource.collectWires(in: dest).first
                ?? KimiExportSource.collectExportRoots(in: [dest]).lazy
                .compactMap { KimiExportSource.collectWires(in: $0).first }
                .first
            guard let wire else {
                try? FileManager.default.removeItem(at: dest)
                throw KimiExportError.wireMissing(source.path)
            }
            return ResolvedWire(wireURL: wire) {
                try? FileManager.default.removeItem(at: dest)
            }
        }

        if KimiExportSource.isExportDirectory(source),
           let wire = KimiExportSource.collectWires(in: source).first
        {
            return ResolvedWire(wireURL: wire, cleanup: nil)
        }

        // Allow pointing directly at agents/*/wire.jsonl beside a sibling ../../manifest.json
        if source.lastPathComponent == "wire.jsonl" {
            return ResolvedWire(wireURL: source, cleanup: nil)
        }

        throw KimiExportError.notAnExport(source.path)
    }

    private static func unzip(_ zip: URL, into destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-qq", "-o", zip.path, "-d", destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw KimiExportError.unzipFailed(zip.path, process.terminationStatus)
        }
    }
}

enum KimiExportError: Error, LocalizedError {
    case notAnExport(String)
    case wireMissing(String)
    case unzipFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .notAnExport(let path):
            return "Not a Kimi export (need manifest.json + agents/*/wire.jsonl): \(path)"
        case .wireMissing(let path):
            return "Kimi export ZIP missing agents/*/wire.jsonl: \(path)"
        case .unzipFailed(let path, let status):
            return "unzip failed (\(status)) for \(path)"
        }
    }
}
