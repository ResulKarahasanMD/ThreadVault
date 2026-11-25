# Claude Code Adapter

Status: **verified against real sessions** under `~/.claude/projects/**/<session-uuid>.jsonl`
(schema sampled 2026-07; message bodies not logged).

## Paths

- Sessions: `~/.claude/projects/<cwd-encoded>/<session-uuid>.jsonl`
- `cwd-encoded` replaces `/` with `-` (lossy when path segments contain hyphens). Prefer the `cwd` field on session lines over decoding the folder name.
- Resolve home via `FileManager.default.homeDirectoryForCurrentUser` (never hardcode username).

## Line schema (observed)

Each line is a JSON object with top-level `type` (no nested `payload` wrapper).

### Dialogue lines

| `type` | Mapping |
|---|---|
| `user` | Message role `.user` when `message.content` is a string (or text parts). Tool-only content (`tool_result` parts) updates ToolCalls, not a user Message. |
| `assistant` | Text parts → `.assistant`; `thinking` parts → `.thinking`; `tool_use` parts → ToolCall (`id`, `name`, `input`). Model from `message.model`. |

Common fields on dialogue lines: `uuid`, `parentUuid`, `sessionId`, `timestamp`, `cwd`, `gitBranch`, `message`.

### Metadata lines (imported selectively)

| `type` | Mapping |
|---|---|
| `ai-title` / `custom-title` | Conversation title (`aiTitle` / `customTitle`) |
| `mode`, `permission-mode`, `system`, `last-prompt`, `file-history-*`, `attachment`, `bridge-session`, … | Ignored for Messages (line retained only if referenced via rawJSON on dialogue rows) |

### Tool results

User lines may include:

- `message.content[]` with `{ type: "tool_result", tool_use_id, content, is_error }`
- Top-level `toolUseResult` (e.g. `{ stdout, stderr, interrupted, … }`) — used to enrich result JSON when present

Matched to pending ToolCalls by `tool_use_id` / `tool_use.id`.

### Branching

`parentUuid` links messages; ThreadVault stores `Message.parentMessageID`. Sidechain rows (`isSidechain: true`) are still imported.

## Continue

- CLI: `claude --resume [sessionId]` (confirmed via `claude --help`)
- Live continue: `claude --resume <sessionId> -p <prompt> --output-format stream-json` via ProcessSupervisor.

## Capabilities (this slice)

`bulkImport`, `incrementalImport`, `liveWatch`, `toolCalls`, `continueConversation`, `streaming`

## Fixtures

- `Fixtures/Synthetic/ClaudeCode/session-sample.jsonl`

## Fragility

- Unknown `type` values → skip (not quarantine).
- Invalid JSONL lines → quarantine, continue.
- Project folder encoding is lossy; always prefer record `cwd`.
- Tool I/O can be huge; stored as Data, never logged.
