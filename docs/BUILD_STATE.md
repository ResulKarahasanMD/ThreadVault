# ThreadVault Build State
Last updated: 2026-09-30T22:50:00+03:00 by Claude Code (Opus 5.5)

## Environment (filled in Phase 1; toolchain re-verified 2026-09-30)
- macOS: 26.6.2 (25G83) | Swift: 6.4 | Xcode: 27.0 (27A266a) | xcodegen: 2.46.0
  - Phase 1 baseline was macOS 26.5.2 (25F84) / Swift 6.3.3 / Xcode 26.6.
  - `make check` green on 2026-09-30 (~107 s): 133 Swift Testing tests in 12 runs passed, 0 failures; app builds unsigned to `.build/DerivedData/Build/Products/Debug/ThreadVault.app`.
  - CLI/session-path lines below were not re-checked on 2026-09-30.
- CLIs: codex, claude, gemini, ollama, cursor-agent, kimi present
- Codex sessions verified: `~/.codex/sessions/**/rollout-*.jsonl`; `codex resume <SESSION_ID>` confirmed
- Claude Code sessions verified: `~/.claude/projects/**/<uuid>.jsonl`; `claude --resume [sessionId]` confirmed
- Gemini CLI layout verified (0.51.0): `~/.gemini/tmp/<project-id>/chats/session-*.json(l)` + `projects.json`; re-check 2026-07-24 still no live chat files
- Ollama verified: daemon `http://127.0.0.1:11434` (0.32.3); `/api/tags` returns models; chat via `/api/chat` stream
- Cursor agent transcripts verified: `~/.cursor/projects/*/agent-transcripts/<uuid>/<uuid>.jsonl` (`role` + `message.content[]`)
- Kimi Code verified: `~/.kimi-code/sessions/**/agents/*/wire.jsonl` + `session_index.jsonl`; live wire bootstrap-only (protocol 1.4); `kimi export` ZIP layout verified; multi-turn needs `/login`
- Antigravity verified: brain `transcript.jsonl` under `~/.gemini/antigravity-ide/`; `state.vscdb` / `conversations/*.db` left opaque (protobuf)

## Phases
- [x] 1 Skeleton
- [x] 2 Domain + Storage
- [x] 3 Import pipeline + AdapterCore
- [x] 4 Export adapters
- [x] 5 Local session adapters — Codex, Claude Code, Gemini CLI
- [x] 6 CLI bridge + Ollama — ProcessSupervisor, streaming, continue, Ollama HTTP
  - [x] 6a ProcessSupervisor + ExecutableResolver + fake-cli fixture tests
  - [x] 6b Wire Codex/Claude Code/Gemini CLI `continueConversation` streaming
  - [x] 6c Ollama local chat (`/api/tags`, `/api/chat` stream; ThreadVault-owned history)
- [x] 7 UI
  - [x] 7a Three-column NavigationSplitView shell + store fetch + preview fixtures
  - [x] 7b Live `AppDatabase` + Import Center (discover / import / Import All Local)
  - [x] 7c Composer → continueConversation streaming into detail (+ persist)
- [x] 8 Crypto + security — AES-GCM at rest + Keychain + SecurityTests
- [x] 9 Wave 2 adapters
  - [x] 9a Cursor Agent transcripts (`CursorLegacy`) + probe docs for Kimi/Antigravity
  - [x] 9b Kimi Code `wire.jsonl` import + continue
  - [x] 9c Antigravity brain `transcript.jsonl` import (`state.vscdb` opaque)
- [x] 10 Polish + threadvault CLI + HANDOFF.md
- [x] 11 Export-folder picker (Import Center + CLI `--path`)
- [x] 12 Plaintext FTS index (v3) + search CLI/UI
- [x] 13 Kimi export ZIP/folder + live bootstrap re-verify (SQLCipher deferred)
- [x] 14 Quarantine browser (UI + CLI)
- [x] 15 Projects (workspace) + Smart Collections filters
- [x] 16 Persist stars + user-saved filter bookmarks (schema v4)
- [x] 17 Markdown export (CLI + UI)
- [x] 18 openOriginal deep links (UI + CLI)
- [x] 19 Tool call cards in detail timeline + list indicator
- [x] 20 Attachment chips + conversation inspector pane
- [x] 21 Code-artifact unified diffs (+/- coloring)

## Current phase
Complete — optional follow-ups under NEXT

## Decisions made
- ProcessSupervisor: absolute binary + argv only; fake-cli tests.
- Continue (6b): Codex/Claude/Gemini via ProcessSupervisor + stream mappers.
- Ollama (6c): no filesystem import; `OutgoingPrompt.priorMessages` carries ThreadVault history; injectable `OllamaTransport` for tests; capabilities `continueConversation` + `streaming` only.
- UI (7a–7c): shell + live DB + Import Center + composer continue streaming/persist.
- Crypto (8): AES-GCM field/blob seal via `VaultCryptoBox`; Keychain master key; ADR 0002.
- Cursor (9a): import `agent-transcripts` JSONL; leave `store.db` opaque for now; continue via `cursor-agent --resume`.
- Kimi (9b): import agent-core `context.append_message` from `wire.jsonl`; skip `turn.prompt` to avoid dupes; continue via `kimi --session -p --output-format stream-json`.
- Antigravity (9c): import brain `transcript.jsonl`; leave `state.vscdb` + conversations SQLite protobuf opaque; no Continue (IDE-only).
- Polish (10): CLI `status|doctor|list|import`; `docs/HANDOFF.md`; Import All Local = all `bulkImport`+`liveWatch` adapters.
- Export picker (11): ChatGPT/Claude/Gemini Takeout via Import Center Choose… or `import --path`; registry `exportAdapter(id:searchRoots:)`.
- FTS (12): app-managed plaintext `message_fts` (v3); message columns stay sealed; `threadvault search` + list search field.
- Kimi export (13): `KimiExport` for `kimi export` ZIP/folder (`manifest.json` + wire); SQLCipher deferred (GRDB SPM needs fork — ADR 0002).
- Quarantine (14): `QuarantineStore` + sidebar list/detail with dismiss; CLI `quarantine` (`--dismiss`, optional `--show-raw`).
- Projects / Smart Collections (15): sidebar groups by `workspacePath`; built-in collections (Continueable / Exports / Local Sessions / Large Threads).
- Stars + saved filters (16): schema v4 `conversation_star` + `saved_filter`; sidebar Saved section; context-menu “Save Filter…”.
- Markdown export (17): `MarkdownExporter` + `threadvault export` (`--conversation` / `--all`) + detail “Export Markdown”.
- openOriginal (18): detail/list affordances + `threadvault open <uuid>`; ChatGPT/Claude prefer `sourceLocator.originalURL`.
- Tool calls (19): `ToolCallStore` + disclosure cards under messages; list wrench indicator; collapsible thinking.
- Attachments / inspector (20): `AttachmentStore` + chips; trailing inspector (source/workspace/tokens/raw JSON).
- Code artifacts (21): `CodeArtifactStore` + `UnifiedDiffParser`; +/- colored diff cards in timeline; list indicator.

## Blockers / open questions
- Cursor IDE Agent auto-run settings still human-only.
- Gemini CLI: still no live chat files; re-verify parser when present.
- Live CLI continue against real binaries needs auth; tests use scripted/fake-cli adapters.
- Kimi multi-turn live capture blocked on `kimi` `/login` / default_model; bootstrap + export ZIP verified.
- SQLCipher requires forking GRDB + SQLCipher.swift dependency ADR — not started.

## NEXT
Optional: Gemini live re-verify; Kimi multi-turn after login; SQLCipher via forked GRDB (new ADR).
