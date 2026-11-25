import Darwin
import Foundation

/// Supervises CLI subprocesses: absolute binary + argv, streamed I/O, timeout, process-group cancel.
public actor ProcessSupervisor {
    private var running: [UUID: RunningProcess] = [:]

    public init() {}

    /// Launch `request.executable` with `request.arguments` only — never a shell.
    public func run(
        _ request: ProcessRequest,
        chunkSink: (any ProcessChunkSink)? = nil
    ) -> AsyncThrowingStream<ProcessEvent, Error> {
        AsyncThrowingStream { continuation in
            let jobID = UUID()
            let task = Task {
                do {
                    try await self.execute(
                        request: request,
                        jobID: jobID,
                        chunkSink: chunkSink,
                        continuation: continuation
                    )
                } catch is CancellationError {
                    continuation.yield(.cancelled)
                    if let chunkSink {
                        try? await chunkSink.persist(.cancelled)
                    }
                    continuation.finish()
                } catch let error as ProcessError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: ProcessError.launchFailed(String(describing: error)))
                }
            }
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.cancel(jobID: jobID)
                    task.cancel()
                }
            }
        }
    }

    public func cancelAll() {
        for id in Array(running.keys) {
            cancel(jobID: id)
        }
    }

    private struct RunningProcess {
        var pid: pid_t
        var stdoutRead: FileHandle
        var stderrRead: FileHandle
    }

    private func cancel(jobID: UUID) {
        guard let job = running.removeValue(forKey: jobID) else { return }
        Self.terminate(pid: job.pid)
        // Unblock non-blocking readers promptly.
        try? job.stdoutRead.close()
        try? job.stderrRead.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
            Self.killHard(pid: job.pid)
        }
    }

    private func execute(
        request: ProcessRequest,
        jobID: UUID,
        chunkSink: (any ProcessChunkSink)?,
        continuation: AsyncThrowingStream<ProcessEvent, Error>.Continuation
    ) async throws {
        try ExecutableResolver.validate(request.executable)
        if let cwd = request.workingDirectory {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDir), isDir.boolValue else {
                throw ProcessError.invalidWorkingDirectory(cwd.path)
            }
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let pid = try Self.spawn(
            executable: request.executable,
            arguments: request.arguments,
            workingDirectory: request.workingDirectory,
            environment: Self.buildEnvironment(
                allowlist: request.environmentAllowlist,
                extra: request.extraEnvironment
            ),
            stdout: stdoutPipe,
            stderr: stderrPipe
        )
        let stdoutRead = stdoutPipe.fileHandleForReading
        let stderrRead = stderrPipe.fileHandleForReading
        Self.setNonBlocking(stdoutRead)
        Self.setNonBlocking(stderrRead)
        running[jobID] = RunningProcess(pid: pid, stdoutRead: stdoutRead, stderrRead: stderrRead)

        let stdoutTask = Task {
            await Self.readLines(
                fileHandle: stdoutRead,
                isStdout: true,
                outputMode: request.outputMode,
                chunkSink: chunkSink,
                continuation: continuation
            )
        }
        let stderrTask = Task {
            await Self.readLines(
                fileHandle: stderrRead,
                isStdout: false,
                outputMode: .lineBuffered,
                chunkSink: chunkSink,
                continuation: continuation
            )
        }

        let exitCode: Int32
        do {
            exitCode = try await Self.wait(pid: pid, timeout: request.timeout)
        } catch ProcessError.timedOut {
            Self.terminate(pid: pid)
            try? stdoutRead.close()
            try? stderrRead.close()
            try? await Task.sleep(for: .milliseconds(200))
            Self.killHard(pid: pid)
            _ = try? await Self.wait(pid: pid, timeout: .seconds(2))
            running.removeValue(forKey: jobID)
            await stdoutTask.value
            await stderrTask.value
            continuation.yield(.timedOut)
            if let chunkSink { try await chunkSink.persist(.timedOut) }
            continuation.finish(throwing: ProcessError.timedOut)
            return
        } catch is CancellationError {
            Self.terminate(pid: pid)
            try? stdoutRead.close()
            try? stderrRead.close()
            try? await Task.sleep(for: .milliseconds(200))
            Self.killHard(pid: pid)
            _ = try? await Self.wait(pid: pid, timeout: .seconds(2))
            running.removeValue(forKey: jobID)
            await stdoutTask.value
            await stderrTask.value
            continuation.yield(.cancelled)
            if let chunkSink { try? await chunkSink.persist(.cancelled) }
            continuation.finish()
            return
        }

        running.removeValue(forKey: jobID)
        await stdoutTask.value
        await stderrTask.value

        let exited = ProcessEvent.exited(code: exitCode)
        continuation.yield(exited)
        if let chunkSink { try await chunkSink.persist(exited) }
        continuation.finish()
    }

    // MARK: - Environment

    nonisolated private static func buildEnvironment(
        allowlist: ProcessEnvironmentAllowlist,
        extra: [String: String]
    ) -> [String: String] {
        let parent = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in allowlist.keys {
            if let value = parent[key] {
                env[key] = value
            }
        }
        for (key, value) in extra {
            env[key] = value
        }
        return env
    }

    // MARK: - posix_spawn

    nonisolated private static func spawn(
        executable: URL,
        arguments: [String],
        workingDirectory: URL?,
        environment: [String: String],
        stdout: Pipe,
        stderr: Pipe
    ) throws -> pid_t {
        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        let stdoutWrite = stdout.fileHandleForWriting.fileDescriptor
        let stderrWrite = stderr.fileHandleForWriting.fileDescriptor
        let stdoutRead = stdout.fileHandleForReading.fileDescriptor
        let stderrRead = stderr.fileHandleForReading.fileDescriptor

        posix_spawn_file_actions_adddup2(&fileActions, stdoutWrite, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrWrite, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdoutRead)
        posix_spawn_file_actions_addclose(&fileActions, stderrRead)
        posix_spawn_file_actions_addclose(&fileActions, stdoutWrite)
        posix_spawn_file_actions_addclose(&fileActions, stderrWrite)

        if let workingDirectory {
            let chdirResult = posix_spawn_file_actions_addchdir(&fileActions, workingDirectory.path)
            if chdirResult != 0 {
                throw ProcessError.invalidWorkingDirectory(workingDirectory.path)
            }
        }

        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }
        posix_spawnattr_setpgroup(&attrs, 0)
        posix_spawnattr_setflags(&attrs, .init(POSIX_SPAWN_SETPGROUP))

        let argvStrings = [executable.path] + arguments
        var argvC: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        argvC.append(nil)
        defer {
            for ptr in argvC {
                if let ptr { free(ptr) }
            }
        }

        let envPairs = environment.map { "\($0.key)=\($0.value)" }
        var envC: [UnsafeMutablePointer<CChar>?] = envPairs.map { strdup($0) }
        envC.append(nil)
        defer {
            for ptr in envC {
                if let ptr { free(ptr) }
            }
        }

        var pid: pid_t = 0
        let result = argvC.withUnsafeMutableBufferPointer { argvBuf in
            envC.withUnsafeMutableBufferPointer { envBuf in
                posix_spawn(
                    &pid,
                    executable.path,
                    &fileActions,
                    &attrs,
                    argvBuf.baseAddress,
                    envBuf.baseAddress
                )
            }
        }
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()

        guard result == 0 else {
            throw ProcessError.launchFailed("posix_spawn failed: \(result)")
        }
        return pid
    }

    nonisolated private static func terminate(pid: pid_t) {
        _ = kill(-pid, SIGTERM)
        _ = kill(pid, SIGTERM)
    }

    nonisolated private static func killHard(pid: pid_t) {
        _ = kill(-pid, SIGKILL)
        _ = kill(pid, SIGKILL)
    }

    nonisolated private static func setNonBlocking(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return }
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    nonisolated private static func wait(
        pid: pid_t,
        timeout: Duration?
    ) async throws -> Int32 {
        let deadline: ContinuousClock.Instant? = timeout.map { ContinuousClock.now + $0 }
        while true {
            if Task.isCancelled {
                throw CancellationError()
            }
            if let deadline, ContinuousClock.now >= deadline {
                throw ProcessError.timedOut
            }

            var status: Int32 = 0
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                if tv_wifexited(status) {
                    return tv_wexitstatus(status)
                }
                if tv_wifsignaled(status) {
                    return tv_wtermsig(status) + 128
                }
                return status
            }
            if waited == -1 {
                let err = errno
                if err == ECHILD {
                    return 0
                }
                throw ProcessError.launchFailed("waitpid failed: \(err)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    nonisolated private static func readLines(
        fileHandle: FileHandle,
        isStdout: Bool,
        outputMode: ProcessOutputMode,
        chunkSink: (any ProcessChunkSink)?,
        continuation: AsyncThrowingStream<ProcessEvent, Error>.Continuation
    ) async {
        var buffer = Data()
        let fd = fileHandle.fileDescriptor
        var tmp = [UInt8](repeating: 0, count: 4096)

        while !Task.isCancelled {
            let n = tmp.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }

            if n > 0 {
                buffer.append(contentsOf: tmp.prefix(n))
                while let range = buffer.range(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                    buffer.removeSubrange(buffer.startIndex...range.lowerBound)
                    await emitLine(
                        lineData,
                        isStdout: isStdout,
                        outputMode: outputMode,
                        chunkSink: chunkSink,
                        continuation: continuation
                    )
                }
                continue
            }

            if n == 0 {
                // EOF
                break
            }

            // n < 0
            if errno == EAGAIN || errno == EWOULDBLOCK {
                try? await Task.sleep(for: .milliseconds(15))
                continue
            }
            // Closed / interrupted
            break
        }

        if !buffer.isEmpty {
            await emitLine(
                buffer,
                isStdout: isStdout,
                outputMode: outputMode,
                chunkSink: chunkSink,
                continuation: continuation
            )
        }
    }

    nonisolated private static func emitLine(
        _ lineData: Data,
        isStdout: Bool,
        outputMode: ProcessOutputMode,
        chunkSink: (any ProcessChunkSink)?,
        continuation: AsyncThrowingStream<ProcessEvent, Error>.Continuation
    ) async {
        let event: ProcessEvent
        if isStdout {
            switch outputMode {
            case .lineBuffered:
                event = .stdoutLine(String(decoding: lineData, as: UTF8.self))
            case .ndjson:
                let trimmed = lineData.trimmingASCIIWhitespace()
                guard !trimmed.isEmpty else { return }
                event = .stdoutJSON(trimmed)
            }
        } else {
            event = .stderrLine(String(decoding: lineData, as: UTF8.self))
        }
        continuation.yield(event)
        if let chunkSink {
            try? await chunkSink.persist(event)
        }
    }
}

// MARK: - Wait status helpers (Darwin)

private func tv_wifexited(_ status: Int32) -> Bool {
    (status & 0o177) == 0
}

private func tv_wexitstatus(_ status: Int32) -> Int32 {
    (status >> 8) & 0xff
}

private func tv_wifsignaled(_ status: Int32) -> Bool {
    let term = status & 0o177
    return term != 0 && term != 0o177
}

private func tv_wtermsig(_ status: Int32) -> Int32 {
    status & 0o177
}

private extension Data {
    func trimmingASCIIWhitespace() -> Data {
        var start = startIndex
        var end = endIndex
        let ws: Set<UInt8> = [0x09, 0x0A, 0x0D, 0x20]
        while start < end, ws.contains(self[start]) { start += 1 }
        while end > start, ws.contains(self[end - 1]) { end -= 1 }
        return subdata(in: start..<end)
    }
}
