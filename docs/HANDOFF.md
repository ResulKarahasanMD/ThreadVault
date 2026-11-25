# ThreadVault Handoff

Personal local-first macOS archive for AI conversations. No server, no telemetry, no App Store.

## What works

| Area | Notes |
|---|---|
| Library | `~/Library/Application Support/ThreadVault/threadvault.sqlite` + CAS `Objects/` |
| Crypto | AES-GCM at rest; Keychain master key (`VaultCryptoBox`) |
| UI | Three-column shell + inspector, Import Center, Continue, Quarantine, Projects, Smart Collections, Saved filters, Stars, Markdown export, Open Original, Tool calls, Attachment chips, Code-artifact diffs |
| CLI | `threadvault status\|doctor\|list\|search\|quarantine\|export\|open\|import` (see below) |
| Import | Export adapters + local session adapters (Codex, Claude Code, Gemini CLI, Cursor, Kimi, Antigravity) |
| Continue | Codex / Claude Code / Gemini CLI / Cursor / Kimi / Ollama (capability-gated) |

## Build & run

```bash
cd /path/to/ThreadVault
make check          # swift test + mac app build
swift run threadvault status
swift run threadvault doctor
swift run threadvault list --limit 20
swift run threadvault search "bosutinib"
swift run threadvault quarantine
swift run threadvault export --conversation <uuid> --out ./thread.md
swift run threadvault export --all --out ./threadvault-export
swift run threadvault open <conversation-uuid>
swift run threadvault import --adapter Codex
swift run threadvault import --all-local
swift run threadvault import --adapter ChatGPTExport --path ~/Downloads/chatgpt-export
swift run threadvault import --adapter KimiExport --path ~/Downloads/kimi-session.zip
```

App: open `Apps/ThreadVaultMac` via `make` / Xcode. SPM package is the source of truth (ADR 0001).

### CLI flags

- `--root <dir>` — alternate library root
- `--ephemeral-crypto` — disposable AES key (test roots only; cannot decrypt Keychain-sealed live DB)
- `import --path <dir|zip>` — required for ChatGPTExport / ClaudeExport / GeminiTakeout / KimiExport
- `search <query>` — FTS over message bodies/titles
- `quarantine` — list quarantined rows; `--dismiss <id>`; optional `--show-raw`
- `export --conversation <uuid> [--out file.md]` — Markdown to file or stdout
- `export --all --out <dir>` — one `.md` per conversation
- `open <uuid>` — openOriginal deep link (ChatGPT / Claude / Gemini Takeout)

## Resume protocol

State lives in `docs/BUILD_STATE.md`. One phase/slice per turn → green tests → commit → end with `NEXT:`.

## Adapter map

Docs under `docs/adapters/`. Local-session = `bulkImport` + `liveWatch` (Import All Local / `import --all-local`). Export archives need a folder (Import Center **Choose Folder…** or CLI `--path`).

| Adapter id | Import path (typical) | Continue |
|---|---|---|
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | `codex exec resume` |
| ClaudeCode | `~/.claude/projects/**/<uuid>.jsonl` | `claude --resume` |
| GeminiCLI | `~/.gemini/tmp/**/chats/session-*` | `gemini` resume |
| CursorLegacy | `~/.cursor/projects/*/agent-transcripts/**/*.jsonl` | `cursor-agent --resume` |
| Kimi | `~/.kimi-code/sessions/**/agents/*/wire.jsonl` | `kimi --session -p` |
| KimiExport | `kimi export` ZIP or unzipped folder | none |
| AntigravityLegacy | `~/.gemini/antigravity*/brain/**/transcript.jsonl` | none (IDE) |
| Ollama | none (TV-owned history) | HTTP `/api/chat` |
| ChatGPTExport / ClaudeExport / GeminiTakeout | user-picked export folder | none |

Opaque (documented, not parsed): Cursor `store.db`, Antigravity `state.vscdb` + `conversations/*.db`. Kimi live multi-turn still needs `/login` for a prompt capture (bootstrap wire + export ZIP verified).

## Security notes

- Never log message bodies or provider credentials.
- ProcessSupervisor: absolute binary + argv only (no `sh -c`).
- Provider tokens must not be stored in SQLite; CLIs own auth.
- FTS indexes plaintext tokens for search; `message` columns stay AES-GCM sealed (ADR 0002).

## Known gaps

- Live CLI continue needs real provider auth; tests use `Fixtures/Process/fake-cli`.
- Gemini CLI: still no live `session-*.json(l)` on disk (re-check when present).
- SQLCipher whole-DB encryption deferred (requires forking GRDB; see ADR 0002).
- Stars and saved filter bookmarks persist in schema v4.

## Layout

- `Sources/` — SPM libraries + `threadvault` CLI
- `Apps/ThreadVaultMac/` — thin app shell
- `Tests/` / `Fixtures/` — synthetic data + fake-cli
- `docs/` — BUILD_STATE, ADRs, adapter notes
