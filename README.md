# ThreadVault

A local-first archive for your AI conversations on macOS. ThreadVault imports chat exports and coding-agent session files from several tools into one SQLite library, encrypts message content at rest, and lets you browse, search and export it from a Mac app or a CLI. Nothing is uploaded anywhere.

## Sources

| Adapter | Reads |
|---|---|
| ChatGPT export | Account data export |
| Claude export | Account data export |
| Gemini Takeout | Google Takeout archive |
| Claude Code | Local session files |
| Codex | Local session files |
| Gemini CLI | Local session files |
| Cursor | Agent transcripts |
| Antigravity | Local transcripts |
| Kimi | Local sessions and export archives |
| Ollama | Local chats started from ThreadVault |

Format notes for each adapter are in [docs/adapters](docs/adapters).

## How data is stored

- SQLite through [GRDB](https://github.com/groue/GRDB.swift), with an FTS5 index for search.
- Message bodies, titles, raw JSON and blobs are sealed with AES-GCM. The 256-bit key lives in the Keychain. Structural metadata (ids, hashes, providers) stays readable. See [ADR 0002](docs/adr/0002-aes-gcm-at-rest.md).
- The full-text index is plaintext: search works on it directly.
- Auth tokens are never stored.

## Requirements

macOS 27.0.1 or later and a Swift 6 toolchain (Xcode 27). The Mac app shell is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## Build and test

```bash
make build    # swift build
make test     # swift test
make check    # build + test + Mac app (runs xcodegen first)
```

## CLI

```bash
swift run threadvault --help
```

The CLI covers library status, a health check that also discovers local session sources, listing, full-text search, quarantine review, Markdown export and import through the registered adapters.

## Layout

| Target | Role |
|---|---|
| `ThreadVaultDomain` | Pure model, no dependencies |
| `ThreadVaultStorage` | SQLite via GRDB |
| `ThreadVaultSearch` | FTS5 search |
| `ThreadVaultCrypto` | At-rest encryption |
| `ThreadVaultImport`, `ThreadVaultAdapters` | Import pipeline and per-tool adapters |
| `ThreadVaultProcess`, `ThreadVaultUI` | Process supervision, SwiftUI |
| `threadvault` | CLI |
| `Apps/ThreadVaultMac` | Mac app shell generated with XcodeGen |

Design decisions are recorded in [docs/adr](docs/adr). Everything under `Fixtures/Synthetic` is synthetic test data.

## License

[MIT](LICENSE). ThreadVault is not affiliated with the vendors of the tools it imports from.
