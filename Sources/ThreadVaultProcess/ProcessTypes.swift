import Foundation

/// How child stdout is framed for consumers.
public enum ProcessOutputMode: Sendable, Hashable {
    /// Emit one `stdoutLine` per newline-delimited chunk.
    case lineBuffered
    /// Emit one `stdoutJSON` per newline-delimited JSON object (NDJSON).
    case ndjson
}

/// Environment keys copied from the parent process into the child (plus `extraEnvironment`).
public struct ProcessEnvironmentAllowlist: Sendable, Hashable {
    public var keys: Set<String>

    public init(keys: Set<String>) {
        self.keys = keys
    }

    public static let `default` = ProcessEnvironmentAllowlist(keys: [
        "PATH",
        "HOME",
        "USER",
        "LOGNAME",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "TERM",
        "TMPDIR",
        "XPC_FLAGS",
        "SSH_AUTH_SOCK",
    ])
}

/// Launch description — absolute executable + argv only (never a shell string).
public struct ProcessRequest: Sendable, Hashable {
    public var executable: URL
    public var arguments: [String]
    public var workingDirectory: URL?
    public var environmentAllowlist: ProcessEnvironmentAllowlist
    public var extraEnvironment: [String: String]
    public var timeout: Duration?
    public var outputMode: ProcessOutputMode

    public init(
        executable: URL,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environmentAllowlist: ProcessEnvironmentAllowlist = .default,
        extraEnvironment: [String: String] = [:],
        timeout: Duration? = nil,
        outputMode: ProcessOutputMode = .lineBuffered
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environmentAllowlist = environmentAllowlist
        self.extraEnvironment = extraEnvironment
        self.timeout = timeout
        self.outputMode = outputMode
    }
}

public enum ProcessEvent: Sendable, Hashable {
    case stdoutLine(String)
    case stdoutJSON(Data)
    case stderrLine(String)
    case exited(code: Int32)
    case timedOut
    case cancelled
}

public enum ProcessError: Error, Sendable, Equatable {
    case executableNotFound(String)
    case executableNotAbsolute(String)
    case executableNotExecutable(String)
    case invalidWorkingDirectory(String)
    case launchFailed(String)
    case timedOut
    case cancelled
}

/// Optional incremental persistence hook (crash loses at most the in-flight chunk).
public protocol ProcessChunkSink: Sendable {
    func persist(_ event: ProcessEvent) async throws
}

/// In-memory sink for tests / callers that buffer before DB write.
public actor MemoryChunkSink: ProcessChunkSink {
    public private(set) var events: [ProcessEvent] = []

    public init() {}

    public func persist(_ event: ProcessEvent) async throws {
        events.append(event)
    }

    public func snapshot() -> [ProcessEvent] { events }
}
