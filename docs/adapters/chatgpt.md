# ChatGPT Export Adapter

Status: **implemented against documented format + synthetic/golden fixtures**.  
Real `conversations.json` exports were observed on this machine (iCloud/Google Drive
copies, ~6.5MB and ~22MB). Full in-session schema dump was skipped after iCloud
reads stalled; structure matches the official ChatGPT data export.

## Source

- Official ChatGPT account export ZIP → `conversations.json` (top-level array).
- Optional sibling folders for uploaded files (moved into CAS by later polish).
- Capabilities: `bulkImport`, `branching`, `openOriginal`, `attachments` (paths recorded).
- Continue: **not supported** — `openOriginal` → `https://chatgpt.com/c/<id>`.

## Observed / documented shape

```json
[
  {
    "id": "conversation-uuid",
    "title": "…",
    "create_time": 1710000000.0,
    "update_time": 1710000001.0,
    "current_node": "leaf-node-id",
    "mapping": {
      "node-id": {
        "id": "node-id",
        "parent": "parent-id-or-null",
        "children": ["child-a", "child-b"],
        "message": {
          "id": "message-id",
          "author": { "role": "user|assistant|system|tool" },
          "create_time": 1710000000.0,
          "content": {
            "content_type": "text|code|multimodal_text|thoughts|…",
            "parts": ["…"]
          }
        }
      }
    }
  }
]
```

## Parsing rules

1. **Walk the tree** via `parent` / `children` — never flatten by map iteration order.
2. Emit **every node that has a `message`**, preserving forks with `parentMessageID`.
3. Default UI leaf chain follows `current_node` ancestry (stored as source hint; all
   branches remain in the archive).
4. `content.parts` → markdown; `content_type` `thoughts` → role `.thinking`;
   `code` parts retain fenced language when present.
5. Root client nodes with `message: null` are skipped (no quarantine).
6. Malformed conversation objects → `QuarantineEvent` with raw bytes; run continues.

## Verification

- Synthetic branching fixture: `Fixtures/Synthetic/ChatGPT/branching.json`
- Golden expectations covered by `AdapterTests` / ChatGPT parser tests.
- Live re-parse of the user’s export: deferred (iCloud latency); mark follow-up.

## Fragility

- New `content_type` values → best-effort text extraction + `.unknown` role when needed.
- `parts` may contain non-string multimodal objects — stringify conservatively.
- Export schema drifts; keep raw JSON on every message.
