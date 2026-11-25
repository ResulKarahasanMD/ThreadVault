import Foundation

/// Resolves ThreadVault directories from the current user's home — never hardcode usernames.
public struct AppSupportPaths: Sendable, Hashable {
    public let rootDirectory: URL

    public var databaseURL: URL {
        rootDirectory.appendingPathComponent("threadvault.sqlite", isDirectory: false)
    }

    public var objectsDirectory: URL {
        rootDirectory.appendingPathComponent("Objects", isDirectory: true)
    }

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    /// `~/Library/Application Support/ThreadVault`
    public static func live(fileManager: FileManager = .default) throws -> AppSupportPaths {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let root = support.appendingPathComponent("ThreadVault", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        return AppSupportPaths(rootDirectory: root)
    }

    /// Isolated root for tests — caller owns lifetime of the directory.
    public static func temporary(fileManager: FileManager = .default) throws -> AppSupportPaths {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("ThreadVault-Tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: root.appendingPathComponent("Objects", isDirectory: true),
            withIntermediateDirectories: true
        )
        return AppSupportPaths(rootDirectory: root)
    }
}
