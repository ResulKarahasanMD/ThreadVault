# ADR 0002 — AES-GCM at-rest encryption

## Context

ThreadVault stores conversation bodies, titles, raw JSON, quarantine bytes, and CAS blobs on
disk. The hard invariant is that the SQLite `message` / `conversation` columns and Objects tree
alone must not yield plaintext message content. Auth tokens are never stored; the only secret
ThreadVault holds is a local AES-256 key.

## Options

1. **SQLCipher** whole-database encryption — strong, but adds a native dependency beyond GRDB
   and complicates `swift test` / SPM.
2. **AES-GCM field encryption** with a Keychain master key — encrypt sensitive columns and blobs;
   leave structural metadata (ids, hashes, providers) readable for dedup/FTS plumbing.
3. **macOS FileVault-only** — out of our control; does not satisfy “DB file alone”.

## Decision

Option 2. `VaultCryptoBox` seals UTF-8 fields as `tv1.` + base64(AES-GCM combined) and blobs as
`TV1\0` + combined. The 256-bit key lives in the Keychain
(`local.threadvault.crypto` / `master-key-aes-256`, `WhenUnlockedThisDeviceOnly`). Temporary
databases use an ephemeral in-memory key.

`content_hash` and identity columns stay plaintext so dedup indexes keep working.

### Search (v3)

FTS5 is **app-managed** (`message_fts`) and stores **plaintext tokens** for body/title search.
`MessageStore` indexes plaintext at write time; `message.content_markdown` remains sealed.
Migration `v3_plaintext_fts` rebuilds the index by decrypting existing rows once with the library
key. This is an intentional trade-off: searchable local archive vs. ciphertext-only DB file.

**SQLCipher deferred:** GRDB’s SPM build has no pre-built SQLCipher product — enabling it requires
forking GRDB and pulling `SQLCipher.swift` (extra dependency → needs its own ADR). Field AES-GCM +
FileVault remain the at-rest posture until that cost is justified.

Legacy rows without the envelope prefix open as plaintext and re-seal on the next write.

## Consequences

- Import/UI paths must pass `database.crypto` into store helpers.
- Losing the Keychain item makes sealed columns undecryptable — acceptable for a personal local
  archive; document recovery as “restore Keychain backup”.
- Disk forensics can recover FTS tokens; treat the library like any local plaintext notes app for
  searchability, while exports of the `message` table alone still look like ciphertext.
