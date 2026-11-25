# Claude.ai Export Adapter

Status: **implemented from documented Anthropic account-export shape + synthetic fixtures**.  
No Claude.ai account export ZIP was found under Downloads/Desktop in this session
(`unverified` against live user data).

## Source

- Official Claude.ai account data export → typically `conversations.json`
  (sometimes nested under a ZIP as `conversations.json`).
- Capabilities: `bulkImport`, `openOriginal`, `attachments`.
- Continue: **not supported** — `openOriginal` → `https://claude.ai/chat/<uuid>`.

## Documented shape

```json
{
  "conversations": [
    {
      "uuid": "conversation-uuid",
      "name": "Title",
      "created_at": "2024-06-01T12:00:00.000000Z",
      "updated_at": "2024-06-01T12:05:00.000000Z",
      "chat_messages": [
        {
          "uuid": "message-uuid",
          "sender": "human|assistant",
          "text": "plain text fallback",
          "content": [
            { "type": "text", "text": "…" },
            { "type": "thinking", "thinking": "…" }
          ],
          "created_at": "2024-06-01T12:00:01.000000Z",
          "attachments": [
            { "file_name": "a.pdf", "file_size": 123, "file_type": "application/pdf" }
          ]
        }
      ]
    }
  ]
}
```

Also accepted: a top-level **array** of conversation objects (no wrapper).

## Parsing rules

1. Emit one `Conversation` per export conversation; `externalID` = `uuid`.
2. Messages are **linear** in `chat_messages` order; `parentMessageID` links to the
   previous message (preserves order without inventing branches).
3. Prefer `content[]` blocks; fall back to `text`.
4. `type: thinking` → role `.thinking`; `sender: human` → `.user`; `assistant` → `.assistant`.
5. Attachments become `Attachment` rows (CAS path placeholder until bytes are copied).
6. Malformed conversation objects → quarantine; run continues.

## Fixtures

- `Fixtures/Synthetic/ClaudeExport/basic.json`
- `Fixtures/Synthetic/ClaudeExport/corrupt_mixed.json`

## Fragility

- Anthropic may rename `sender` values or wrap content differently — keep `rawJSON`.
- Attachment binary paths inside the ZIP vary; metadata-only import is intentional for v1.
