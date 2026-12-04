# Implementation Plan: Collaborative iOS Notes

**Feature** `002-collaborative-ios-notes` · **Git branch** `master` · **Date** 2026-12-04 · [Specification](spec.md)

## Summary

Build a small SwiftUI notes app in `apps/ios` and an always-on sync service in `apps/backend`. Devices keep notes and unconfirmed edits locally. The service merges plain-text changes against a common version and preserves overlapping contributions for review. The first release is a staging trial with two approved iOS installations and synthetic notes hosted on kind2.

## Technical Context

| Area | Decision |
| --- | --- |
| Client | SwiftUI and Foundation, iOS 17+ as the initial deployment target. Native list, text editor, settings, and a conflict review sheet. |
| Service | Node.js 24 LTS (24.15+), TypeScript with erasable types, built-in HTTP and `node:sqlite`. Pin an app-local Linux x86-64 runtime and lock the npm dependencies. |
| Merge | One server-owned three-way merge. Use `diff@9.0.0` for two-way diffs over lossless grapheme tokens and explicit overlap rules for the merge. |
| Storage | One service-owned SQLite database per environment. One app-private atomic view-and-draft checkpoint and one installation credential in Keychain. |
| Sync | One authenticated JSON exchange over a fixed HTTPS origin. A foreground loop runs on activation, local changes, and a short polling interval. The service returns a small full snapshot and an acknowledgement for at most one mutation per exchange. |
| Validation | Node tests for merge, transactions, authorization, and replay. XCTest for checkpoint, editor and sync behavior. Two signed devices for the staging trial and the 30-second catch-up check. |
| Scope | Plain-text create, list, open, edit and conflict review. A few synthetic notes on two approved installations. Production promotion follows staging verification. |
| Hosting | `notes-staging.f7z.io` resolves to kind2. Provision the separate Caddy staging route and systemd service after checking loopback port `18761`. |

## Constitution Check

| Principle | Before design | After design |
| --- | --- | --- |
| Household control | Pass. Pilot limited to approved installations. | The operator issues or revokes each credential and can stop the staging service. Each sync exchange checks approval before reading notes or applying changes. |
| Privacy by default | Pass. Synthetic staging data and a distinct sync destination. | Device names stay local. TLS, Keychain, private state, and metadata-only diagnostics cover both hosts. Builds and service state are isolated per environment. |
| Clear app ownership | Pass. The scope is a single notes workflow. | iOS owns the editor and local checkpoint. The service owns shared versions, conflict records and approvals. The HTTP contract is the boundary between the two apps. |
| Reliable and reversible changes | Pass. Retries and recovery are explicit acceptance cases. | The service commits note changes, conflicts and receipts together. Replayed requests return the original receipt. Device checkpoints preserve unsent edits and edits made during an exchange. |
| Verification on real workflows | Pass. The spec defines a two-device trial. | Use signed iOS builds against isolated staging. Confirm edits across both reconnect orders, failures before acknowledgement, restart, and denied access. Production readiness depends on the recorded trial. |

## Project Structure

### Documentation (this feature)

```text
specs/002-collaborative-ios-notes/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── contracts/
│   ├── sync-api.yaml
│   └── sync-behavior.md
└── quickstart.md
```

### Source Code (repository root)

```text
apps/
├── ios/
│   ├── HouseholdNotes.xcodeproj/
│   ├── HouseholdNotes/
│   └── HouseholdNotesTests/
└── backend/
    ├── package.json
    ├── src/
    ├── test/
    └── deploy/
```

**Structure decision** — One native iOS target per build configuration and one backend process per environment. Keep merge logic in the backend and use the service response to refresh clean notes. The app checkpoints newer drafts before adopting responses.

## Phase 0 Research

The [research decisions](research.md) cover the merge engine, local and server durability, installation approval, iOS version, and deployment. Rollout checks the loopback port, usable disk space, runtime installation, TLS, signing, and physical-device reachability.

## Phase 1 Design

- [Data model](data-model.md) defines revisions, submitted drafts, receipts and conflict review.
- [Sync API](contracts/sync-api.yaml) and [sync behavior](contracts/sync-behavior.md) define the exchange, canonical merge, and retry rules.
- [Quickstart](quickstart.md) defines local checks and the staged acceptance trial.
