# Ollama Adapter

Status: **verified against local daemon** `http://127.0.0.1:11434` (Ollama 0.32.3).
ThreadVault owns conversation history — there is no filesystem session import.

## Endpoints

| Method | Path | Use |
|---|---|---|
| `GET` | `/api/tags` | Discover installed models (`discoverSources`) |
| `POST` | `/api/chat` | Continue chat with `stream: true` (NDJSON) |

Default base URL: `http://127.0.0.1:11434` (overridable).

## Chat request

```json
{
  "model": "<name>",
  "stream": true,
  "messages": [
    { "role": "user|assistant|system|tool", "content": "…" }
  ]
}
```

Prior turns come from `OutgoingPrompt.priorMessages` (UI/DB-owned). The new user turn is
`OutgoingPrompt.text`. Model from `prompt.model` (preferred) or `locator.externalConversationID`.

## Stream events (NDJSON)

Each line: `{ "model", "created_at", "message": { "role", "content", "thinking?" }, "done": bool }`.

Mapped to `LiveConversationEvent`: `textDelta` / `thinkingDelta` / `messageCompleted` / `finished`.

## Capabilities

`continueConversation`, `streaming` only (no bulk/incremental import, no liveWatch).

## Tests

- Fixture NDJSON + `MockOllamaTransport` (no live inference in CI).
- Optional live `/api/tags` smoke when daemon is up.

## Fragility

- Cloud/remote model names appear in `/api/tags` alongside local weights.
- Slow/unavailable models surface as HTTP errors → `AdapterError.unavailable`.
