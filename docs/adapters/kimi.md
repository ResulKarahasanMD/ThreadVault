# Kimi Code Adapter

Status: **implemented** (Phase 9b local sessions + Phase 13 `kimi export` ZIP/folder).

Live probe 2026-07-24: one `~/.kimi-code/sessions/.../wire.jsonl` present — bootstrap-only
(`metadata` / `config.update` / `tools.set_active_tools`, `protocol_version` 1.4); no
`context.append_message` yet (`kimi -p` needs `/login`). Multi-turn covered by synthetic
fixtures. Official export layout verified via `kimi export` (manifest + agents wire).

## Paths (verified 2026-07-23 / 2026-07-24)

- CLI home: `~/.kimi-code/` (binary `~/.kimi-code/bin/kimi`, version 0.29.0+)
- Session index: `~/.kimi-code/session_index.jsonl` lines `{ sessionId, sessionDir, workDir }`
- Session dir: `~/.kimi-code/sessions/<wd_*>/session_<uuid>/`
  - `state.json` — `title`, `workDir`, `createdAt`, `updatedAt`, `agents`
  - `agents/main/wire.jsonl` — agent-core record log (local import source)
- Export: `kimi export [sessionId] -o out.zip` → ZIP with `manifest.json`, `state.json`,
  `agents/*/wire.jsonl` (import via **KimiExport**)
- Desktop app (separate, not imported): `~/Library/Application Support/kimi-desktop/`

## wire.jsonl record map

Agent-core records are flat JSON objects with a `type` field (not the older Python CLI `{timestamp, message:{type,payload}}` envelope).

| Record type | Import behavior |
|---|---|
| `context.append_message` | Primary message source: kosong `{ role, content[], toolCalls[] }` |
| `turn.prompt` / `turn.steer` | Skipped (duplicated by append_message) |
| `metadata`, `config.update`, `tools.*`, `llm.*`, `goal.*`, … | Ignored |
| Invalid JSONL | Quarantined |

Content parts: `text` → body; `think` → `MessageRole.thinking`; `toolCalls[]` → `ToolCall` rows.

`manifest.json` (export) supplies `sessionId`, `title`, `workspaceDir` when path has no `session_*` segment.

## Continue

```
kimi --session <sessionId> --prompt <text> --output-format stream-json
```

Optional `--model`. Stream mapper expects `PromptJsonWriter` lines (`role` + `content` string).

## Capabilities

| Adapter | Capabilities |
|---|---|
| `Kimi` | `bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`, `continueConversation`, `streaming` |
| `KimiExport` | `bulkImport`, `toolCalls` (folder or `.zip` via Import Center / `--path`) |
