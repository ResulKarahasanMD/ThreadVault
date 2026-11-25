# Codex CLI Adapter

Status: **verified against real rollouts** under `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`
(schema sampled 2025–2026; message bodies not logged).

## Paths

- Sessions: `~/.codex/sessions/YYYY/MM/DD/rollout-<timestamp>-<session-uuid>.jsonl`
- Resolve home via `FileManager.default.homeDirectoryForCurrentUser` (never hardcode username).

## Line schema (observed)

Each line is a JSON object:

```json
{ "timestamp": "ISO-8601", "type": "session_meta|response_item|event_msg|turn_context|world_state", "payload": { … } }
```

### `session_meta.payload`

- `id` / `session_id` — session UUID (same value in recent builds)
- `cwd`, `cli_version`, `model_provider`, optional `git` `{ branch, repository_url, commit_hash }`
- Large instruction blobs ignored for display (still retained in raw line JSON on import records)

### `response_item.payload`

| `payload.type` | Mapping |
|---|---|
| `message` | Message; `role` ∈ user/assistant/developer/system; `content[]` parts `input_text` |
| `reasoning` | Message role `.thinking` from `summary[].summary_text` (encrypted_content kept only in rawJSON) |
| `custom_tool_call` | ToolCall (`name`, `input`/`arguments`, `call_id`) |
| `custom_tool_call_output` | ToolCall result (`output` text parts, matched by `call_id`) |

### Continue

- CLI: `codex resume <SESSION_ID> [PROMPT]` (confirmed via `codex resume --help`)
- Live continue: `codex exec resume --json <SESSION_ID> <PROMPT>` via ProcessSupervisor → `LiveConversationEvent` (capabilities include `continueConversation` + `streaming`).

## Capabilities (this slice)

`bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`, `continueConversation`, `streaming`

## Fixtures

- `Fixtures/Synthetic/Codex/rollout-branch.sample.jsonl`

## Fragility

- New `response_item.payload.type` values → quarantine line, continue.
- Role `developer` mapped to `.system`.
- Tool I/O can be huge; stored as Data, never logged.
