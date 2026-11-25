# ADR-0001 — SPM as source of truth

- Status: Accepted
- Date: 2026-07-23

## Context

ThreadVault is a personal macOS app with substantial non-UI logic (import, adapters,
search, storage). Auto-mode agents cannot see the GUI, so unverifiable app-target logic
is a liability. Dependencies must stay minimal and pinned.

## Options

1. Xcode project owns all targets; SPM only for third-party deps.
2. **SPM package owns all libraries + CLI; Xcode app is a thin SwiftUI shell importing products.**
3. Tuist / Bazel multi-project — overkill for a single-user local app.

## Decision

Option 2. `Package.swift` is the source of truth. The macOS app under
`Apps/ThreadVaultMac` imports `ThreadVaultUI` and does not contain business logic.
Allowed third-party dependencies without a further ADR: **GRDB.swift** (pinned exact)
and **swift-argument-parser** (pinned exact). Any other dependency requires a new ADR.

## Consequences

- `swift test` exercises real production code paths.
- `make check` = `swift build` + `swift test` + `xcodebuild` of the thin shell.
- Layering is enforced by SPM target dependencies (Domain has zero I/O deps).
- XcodeGen generates the app project from `Apps/ThreadVaultMac/project.yml`.
