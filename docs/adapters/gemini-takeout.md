# Gemini Takeout Adapter

Status: **implemented from documented Google Takeout “Gemini Apps” My Activity
shape + synthetic fixtures**. Takeout ZIPs exist under Google Drive on this
machine but ZIP central-directory reads timed out (cloud placeholder) —
`unverified` against live Takeout bytes.

## Source

- Google Takeout → `Takeout/My Activity/Gemini Apps/MyActivity.json` (preferred).
- HTML variant: `MyActivity.html` — tolerant scanner; if only HTML is found,
  emit a quarantine/progress hint to re-export Takeout as JSON.
- Capabilities: `bulkImport`, `openOriginal`.
- Continue: **not supported**.

## Documented JSON shape

```json
[
  {
    "header": "Gemini Apps",
    "title": "Prompted … / Asked …",
    "titleUrl": "https://gemini.google.com/app/<id>",
    "subtitles": [
      { "name": "Gemini said: …" }
    ],
    "time": "2024-06-01T12:00:00.000Z",
    "products": ["Gemini Apps"]
  }
]
```

## Parsing rules

1. Discover `MyActivity.json` under search roots (and `**/Gemini Apps/**`).
2. Group items sharing the same `titleUrl` app id into one conversation;
   items without a URL become single-turn conversations.
3. User text from `title` (strip common “Prompted/Asked/Said” prefixes).
4. Assistant text from `subtitles[].name` (strip “Gemini said:”).
5. `openOriginal` uses `titleUrl` when present.
6. HTML-only sources: attempt a regex/time-block scan; always surface the JSON
   re-export hint when structure looks incomplete.

## Fixtures

- `Fixtures/Synthetic/GeminiTakeout/MyActivity.json`
- `Fixtures/Synthetic/GeminiTakeout/MyActivity.html` (hint path)
- `Fixtures/Synthetic/GeminiTakeout/corrupt.json`

## Fragility

- Takeout activity logs are lossy vs full chat transcripts.
- Subtitle formats drift (“Bard said”, localized strings).
- Prefer JSON exports; HTML is best-effort.
