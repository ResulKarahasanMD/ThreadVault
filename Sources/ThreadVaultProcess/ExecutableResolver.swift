import Foundation

/// Resolves CLI binaries to absolute executable URLs without involving a shell.
public enum ExecutableResolver: Sendable {
    /// Resolve a bare command name or absolute path.
    /// - Parameters:
    ///   - nameOrPath: Absolute file path, or a bare name searched in `searchPaths`.
    ///   - searchPaths: Directories to search (order matters). Defaults to common safe locations + PATH entries.
    public static func resolve(
        nameOrPath: String,
        searchPaths: [URL]? = nil
    ) throws -> URL {
        let trimmed = nameOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ProcessError.executableNotFound(nameOrPath)
        }

        if trimmed.contains("/") {
            let url = URL(fileURLWithPath: trimmed)
            try validate(url)
            return url.standardizedFileURL
        }

        let paths = searchPaths ?? defaultSearchPaths()
        for directory in paths {
            let candidate = directory.appendingPathComponent(trimmed, isDirectory: false)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                try validate(candidate)
                return candidate.standardizedFileURL
            }
        }
        throw ProcessError.executableNotFound(trimmed)
    }

    /// Validate an absolute executable path before launch.
    public static func validate(_ url: URL) throws {
        let path = url.path
        guard url.isFileURL else {
            throw ProcessError.executableNotAbsolute(path)
        }
        guard path.hasPrefix("/") else {
            throw ProcessError.executableNotAbsolute(path)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            throw ProcessError.executableNotFound(path)
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw ProcessError.executableNotExecutable(path)
        }
    }

    /// Availability probe for UI — missing CLI → provider unavailable, not click-time failure.
    public static func isAvailable(nameOrPath: String, searchPaths: [URL]? = nil) -> Bool {
        (try? resolve(nameOrPath: nameOrPath, searchPaths: searchPaths)) != nil
    }

    public static func defaultSearchPaths() -> [URL] {
        var dirs: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/bin", isDirectory: true),
            URL(fileURLWithPath: "/bin", isDirectory: true),
        ]
        let home = FileManager.default.homeDirectoryForCurrentUser
        dirs.insert(home.appendingPathComponent(".volta/bin", isDirectory: true), at: 0)
        dirs.insert(home.appendingPathComponent(".local/bin", isDirectory: true), at: 0)
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":") {
                let s = String(entry)
                if !s.isEmpty {
                    dirs.append(URL(fileURLWithPath: s, isDirectory: true))
                }
            }
        }
        // Dedupe while preserving order
        var seen = Set<String>()
        return dirs.filter { url in
            let key = url.standardizedFileURL.path
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }
}
