# Cursor Agent Adapter (`CursorLegacy`)

Status: **verified against real agent transcripts** under
`~/.cursor/projects/*/agent-transcripts/<uuid>/<uuid>.jsonl` (sampled 2026-07-23;
message bodies not logged). Registry id remains `CursorLegacy` for stability.

## Paths

- Transcripts: `~/.cursor/projects/<project-slug>/agent-transcripts/<chat-uuid>/<chat-uuid>.jsonl`
- Resolve home via `FileManager.default.homeDirectoryForCurrentUser`.
- Opaque IDE chats also exist at `~/.cursor/chats/<hash>/<uuid>/store.db` (SQLite blobs) —
  **not parsed** in this slice.

## Line schema (observed)

```json
{ "role": "user"|"assistant", "message": { "content": [ … ] } }
```

| `content[].type` | Mapping |
|---|---|
| `text` | Message markdown (`text` field) |
| `tool_use` | `ToolCall` (`name`, `input` → argumentsJSON) |

Corrupt lines → quarantine; import continues.

## Continue

- CLI: `cursor-agent --resume <chatId> --print --output-format stream-json <prompt>`
- Mapped via `CursorAgentStreamMapper` (best-effort; stream schema may drift).

## Capabilities

`bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`, `continueConversation`, `streaming`

## Fixtures

- `Fixtures/Synthetic/Cursor/agent-transcript-sample.jsonl`

## Fragility

- Project slug → workspace path decoding replaces `-` with `/` (breaks if path segments contain `-`).
- `store.db` format deferred.
