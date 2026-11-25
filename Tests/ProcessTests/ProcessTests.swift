import Foundation
import Testing
import ThreadVaultProcess

@Suite("ProcessTests")
struct ProcessTests {
    @Test("module surface is ready")
    func moduleReady() {
        #expect(ThreadVaultProcess.moduleReady)
    }

    @Test("resolver requires absolute executable paths for slash-containing inputs")
    func resolverRejectsRelative() {
        #expect(throws: ProcessError.self) {
            try ExecutableResolver.resolve(nameOrPath: "relative/bin")
        }
        #expect(throws: ProcessError.self) {
            try ExecutableResolver.resolve(nameOrPath: "./fake")
        }
    }

    @Test("resolver validates absolute fake-cli fixture")
    func resolverAcceptsFakeCLI() throws {
        let url = try ExecutableResolver.resolve(nameOrPath: fakeCLI().path)
        #expect(url.path.hasPrefix("/"))
        #expect(ExecutableResolver.isAvailable(nameOrPath: url.path))
    }

    @Test("streams line-buffered stdout from fake-cli")
    func lineBufferedStdout() async throws {
        let supervisor = ProcessSupervisor()
        let sink = MemoryChunkSink()
        let request = ProcessRequest(
            executable: fakeCLI(),
            arguments: ["echo-lines"],
            outputMode: .lineBuffered
        )

        var lines: [String] = []
        var exitCode: Int32?
        for try await event in await supervisor.run(request, chunkSink: sink) {
            switch event {
            case .stdoutLine(let line): lines.append(line)
            case .exited(let code): exitCode = code
            default: break
            }
        }

        #expect(lines == ["alpha", "beta"])
        #expect(exitCode == 0)
        let persisted = await sink.snapshot()
        #expect(persisted.contains(.stdoutLine("alpha")))
        #expect(persisted.contains(.exited(code: 0)))
    }

    @Test("streams NDJSON objects from fake-cli")
    func ndjsonStdout() async throws {
        let supervisor = ProcessSupervisor()
        let request = ProcessRequest(
            executable: fakeCLI(),
            arguments: ["echo-ndjson"],
            outputMode: .ndjson
        )

        var payloads: [String] = []
        for try await event in await supervisor.run(request) {
            if case .stdoutJSON(let data) = event {
                payloads.append(String(decoding: data, as: UTF8.self))
            }
        }
        #expect(payloads.count == 2)
        #expect(payloads[0].contains("\"type\":\"text\""))
        #expect(payloads[1].contains("\"type\":\"done\""))
    }

    @Test("captures stderr separately")
    func stderrCapture() async throws {
        let supervisor = ProcessSupervisor()
        var stdout: [String] = []
        var stderr: [String] = []
        for try await event in await supervisor.run(
            ProcessRequest(executable: fakeCLI(), arguments: ["echo-stderr"])
        ) {
            switch event {
            case .stdoutLine(let line): stdout.append(line)
            case .stderrLine(let line): stderr.append(line)
            default: break
            }
        }
        #expect(stdout == ["out-ok"])
        #expect(stderr == ["err-msg"])
    }

    @Test("propagates non-zero exit codes")
    func exitCode() async throws {
        let supervisor = ProcessSupervisor()
        var code: Int32?
        for try await event in await supervisor.run(
            ProcessRequest(executable: fakeCLI(), arguments: ["exit-code", "7"])
        ) {
            if case .exited(let value) = event { code = value }
        }
        #expect(code == 7)
    }

    @Test("passes argv without a shell — spaces stay a single argument")
    func argvNoShell() async throws {
        let supervisor = ProcessSupervisor()
        var lines: [String] = []
        for try await event in await supervisor.run(
            ProcessRequest(
                executable: fakeCLI(),
                arguments: ["echo-arg", "hello world; rm -rf /"]
            )
        ) {
            if case .stdoutLine(let line) = event { lines.append(line) }
        }
        #expect(lines == ["ARG:hello world; rm -rf /"])
    }

    @Test("timeout kills a long-running child")
    func timeout() async throws {
        let supervisor = ProcessSupervisor()
        var sawTimeout = false
        var threwTimeout = false
        let started = ContinuousClock.now
        do {
            for try await event in await supervisor.run(
                ProcessRequest(
                    executable: fakeCLI(),
                    arguments: ["sleep", "30"],
                    timeout: .milliseconds(300)
                )
            ) {
                if case .timedOut = event { sawTimeout = true }
            }
        } catch ProcessError.timedOut {
            threwTimeout = true
        }
        let elapsed = ContinuousClock.now - started
        #expect(sawTimeout || threwTimeout)
        #expect(elapsed < .seconds(5))
    }

    @Test("cancelling the stream terminates the child")
    func cancelStream() async throws {
        let supervisor = ProcessSupervisor()
        let stream = await supervisor.run(
            ProcessRequest(executable: fakeCLI(), arguments: ["sleep", "30"])
        )
        let started = ContinuousClock.now
        let collect = Task {
            var events: [ProcessEvent] = []
            do {
                for try await event in stream {
                    events.append(event)
                }
            } catch {
                // Expected when cancelled mid-flight.
            }
            return events
        }
        try await Task.sleep(for: .milliseconds(100))
        collect.cancel()
        _ = await collect.result
        let elapsed = ContinuousClock.now - started
        #expect(elapsed < .seconds(5))

        var exited: Int32?
        for try await event in await supervisor.run(
            ProcessRequest(executable: fakeCLI(), arguments: ["echo-lines"], timeout: .seconds(2))
        ) {
            if case .exited(let code) = event { exited = code }
        }
        #expect(exited == 0)
    }

    @Test("environment allowlist excludes non-approved parent keys")
    func environmentAllowlist() async throws {
        // Launch a tiny check: print env value for a custom key only if present.
        // Use /usr/bin/printenv via absolute path with allowlist excluding our probe key.
        let printenv = URL(fileURLWithPath: "/usr/bin/printenv")
        try ExecutableResolver.validate(printenv)

        let supervisor = ProcessSupervisor()
        var lines: [String] = []
        for try await event in await supervisor.run(
            ProcessRequest(
                executable: printenv,
                arguments: ["THREADVAULT_PROBE_KEY"],
                environmentAllowlist: ProcessEnvironmentAllowlist(keys: ["PATH", "HOME"]),
                extraEnvironment: [:]
            )
        ) {
            if case .stdoutLine(let line) = event { lines.append(line) }
        }
        #expect(lines.isEmpty)

        lines = []
        for try await event in await supervisor.run(
            ProcessRequest(
                executable: printenv,
                arguments: ["THREADVAULT_PROBE_KEY"],
                environmentAllowlist: ProcessEnvironmentAllowlist(keys: ["PATH"]),
                extraEnvironment: ["THREADVAULT_PROBE_KEY": "allowed"]
            )
        ) {
            if case .stdoutLine(let line) = event { lines.append(line) }
        }
        #expect(lines == ["allowed"])
    }

    @Test("spawns the child in the requested working directory")
    func workingDirectory() async throws {
        let pwd = URL(fileURLWithPath: "/bin/pwd")
        try ExecutableResolver.validate(pwd)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let supervisor = ProcessSupervisor()
        var lines: [String] = []
        for try await event in await supervisor.run(
            ProcessRequest(executable: pwd, arguments: ["-P"], workingDirectory: dir)
        ) {
            if case .stdoutLine(let line) = event { lines.append(line) }
        }
        // realpath(3), not resolvingSymlinksInPath(): Foundation strips the
        // /private prefix that `pwd -P` reports for /var.
        let resolved = try #require(realpath(dir.path, nil))
        defer { free(resolved) }
        #expect(lines == [String(cString: resolved)])
    }
}

private func fakeCLI() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Process/fake-cli")
}
