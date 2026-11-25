# Gemini CLI Adapter

Status: **schema verified from Gemini CLI 0.51.0** (`@google/gemini-cli` ChatRecordingService /
`chatRecordingTypes`) plus local path layout under `~/.gemini`. Re-checked 2026-07-24: still no
resumable `session-*.json(l)` chat files on disk; parser covered by synthetic fixtures matching
upstream types.

## Paths

- Sessions: `~/.gemini/tmp/<project-id>/chats/session-*.json` or `session-*.jsonl`
- Project id: slug from `~/.gemini/projects.json` (maps absolute workspace → short id), or legacy
  SHA-256 of project root (auto-migrated by Gemini CLI).
- `.project_root` may exist beside the project temp dir.
- Resolve home via `FileManager.default.homeDirectoryForCurrentUser`.

## File formats

### Modern JSONL (preferred)

Append-only lines:

| Record | Shape |
|---|---|
| Partial metadata | `{ sessionId, projectHash, startTime?, lastUpdated?, summary?, … }` |
| Message | `{ id, type, timestamp, content, … }` — see below |
| Metadata patch | `{ "$set": { … } }` (may replace `messages`) |
| Rewind | `{ "$rewindTo": "<message-id>" }` — drop that message and all after |

### Legacy JSON

Single object `ConversationRecord` with `sessionId`, `projectHash`, `messages[]`.

### Message types

| `type` | Mapping |
|---|---|
| `user` | Message `.user` (skip `<session_context>` / `<hook_context>` prompts) |
| `gemini` | Text → `.assistant`; `thoughts[]` → `.thinking`; `toolCalls[]` → ToolCall |
| `info` / `error` / `warning` | Ignored for dialogue import |

`content` / `displayContent` are Gemini `PartListUnion` (string or `{ text }` parts). Prefer
`displayContent` for user-visible text when present.

### ToolCallRecord

`id`, `name`, `args`, optional `result`, `status` (`success`/`error`/…), `timestamp`,
`displayName`, `resultDisplay`.

## Continue

- CLI: `gemini --resume [latest|index|uuid]` (confirmed via help + docs)
- Also `--session-file`, `--list-sessions`
- Live continue: `gemini --resume <id> -p <prompt> --output-format stream-json` via ProcessSupervisor.

## Capabilities (this slice)

`bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`, `continueConversation`, `streaming`

## Fixtures

- `Fixtures/Synthetic/GeminiCLI/session-sample.jsonl`
- `Fixtures/Synthetic/GeminiCLI/session-legacy-sample.json`

## Fragility

- Invalid JSONL lines → quarantine, continue.
- Unknown message types → skip.
- Project slug vs hash: discover all `tmp/*/chats/session-*`; resolve workspace via `projects.json` when possible.
- Tool I/O can be huge; stored as Data, never logged.
