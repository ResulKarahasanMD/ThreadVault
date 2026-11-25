import Foundation
import Testing

@Suite("CLITests")
struct CLITests {
    @Test("threadvault status --help exits 0")
    func statusHelp() throws {
        let result = try runCLI(arguments: ["status", "--help"])
        #expect(result.status == 0)
        #expect(result.stdout.contains("library path") || result.stdout.contains("Show library"))
    }

    @Test("threadvault status on ephemeral root reports zero conversations")
    func statusEphemeralRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThreadVault-CLI-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try runCLI(arguments: [
            "status",
            "--root", root.path,
            "--ephemeral-crypto",
        ])
        #expect(result.status == 0)
        #expect(result.stdout.contains("threadvault"))
        #expect(result.stdout.contains("conversations: 0"))
        #expect(result.stdout.contains("Codex"))
    }

    @Test("threadvault list on empty ephemeral root")
    func listEmpty() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThreadVault-CLI-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try runCLI(arguments: [
            "list",
            "--root", root.path,
            "--ephemeral-crypto",
        ])
        #expect(result.status == 0)
        #expect(result.stdout.contains("No conversations"))
    }

    @Test("threadvault import requires adapter or all-local")
    func importRequiresFlag() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThreadVault-CLI-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try runCLI(arguments: [
            "import",
            "--root", root.path,
            "--ephemeral-crypto",
        ])
        #expect(result.status != 0)
    }
}

private struct CLIResult {
    var status: Int32
    var stdout: String
    var stderr: String
}

private func runCLI(arguments: [String]) throws -> CLIResult {
    let binary = threadvaultBinaryURL()
    #expect(FileManager.default.isExecutableFile(atPath: binary.path))

    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()

    let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return CLIResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
}

private func threadvaultBinaryURL() -> URL {
    // Prefer swift build product next to the test bundle's package root.
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let candidates = [
        packageRoot.appendingPathComponent(".build/debug/threadvault"),
        packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/threadvault"),
        packageRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug/threadvault"),
    ]
    for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
        return url
    }
    return candidates[0]
}
