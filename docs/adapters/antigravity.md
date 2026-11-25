# Antigravity Adapter (`AntigravityLegacy`)

Status: **implemented** (Phase 9c) — brain transcript JSONL import. Registry id remains
`AntigravityLegacy` for stability.

## Paths (verified 2026-07-24)

### Import source (parsed)

- `~/.gemini/antigravity-ide/brain/<cascade-uuid>/.system_generated/logs/transcript.jsonl`
- Also watches `~/.gemini/antigravity/` if present (non-IDE product layout)
- Prefers `transcript.jsonl` over `transcript_full.jsonl` (deduped per cascade)

### Opaque (not parsed)

- `~/Library/Application Support/Antigravity{, IDE}/User/**/state.vscdb` — VS Code ItemTable;
  Antigravity sync keys store **protobuf** (e.g. `antigravityUnifiedStateSync.trajectorySummaries`)
- `~/.gemini/antigravity-ide/conversations/<cascade-uuid>.db` — SQLite with protobuf `step_payload` blobs
- Extension webviews under `~/.antigravity/extensions/` (ChatGPT / Claude Code UIs)

## Transcript step map

| `type` | Import |
|---|---|
| `USER_INPUT` | User message; body from `<USER_REQUEST>` when present |
| `PLANNER_RESPONSE` + `content` | Assistant message |
| `PLANNER_RESPONSE` + `tool_calls` | ToolCall rows (+ empty assistant placeholder) |
| `VIEW_FILE` / other tool steps | Tool message (truncated summary) + ToolCall |
| `CONVERSATION_HISTORY`, `KNOWLEDGE_ARTIFACTS` | Skipped |
| Invalid JSONL | Quarantined |

## Continue

None — Antigravity is IDE-only (no official CLI resume). Capabilities omit `continueConversation` / `streaming`.

## Capabilities

`bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`
