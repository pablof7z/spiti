# Idea Research: Collaborative iOS Notes

- **Slug** `collaborative-ios-notes`
- **Created** 2026-12-04
- **Evidence confidence (overall)** Medium. Upstream documentation and local records establish the available primitives and platform constraints. Household usage and end-to-end behavior remain unverified.

## Users & Demand

- **Stated demand.** Pablo wants a minimal notes app that multiple iOS devices can edit offline and sync through kind2. Each device can choose a display name. The intake leaves the first household workflow and detailed data model open. (Cited, high) [Intake][intake]
- **Observed behavior.** The intake contains one direct request. It includes no observation of how household members share notes today or how often edits overlap. (Cited, high for the evidence available) [Intake][intake]

## Prior Art

- **Loro.** Loro documents collaborative text and exchange of incremental updates. Its Swift bindings expose snapshot and update import/export, and the Swift package manifest declares iOS support and a binary XCFramework dependency. The bindings are described as experimental. (Cited, high for the published interfaces) [Loro][loro], [Loro Swift][loro-swift], [Swift package manifest][loro-package]
- **Automerge.** Automerge has Swift bindings and a reference sync server. Its Swift repository layer adds network and storage providers for multiple documents. That layer describes its API as unstable. (Cited, high for the published interfaces) [Automerge Swift][am-swift], [Swift repository layer][am-repo-swift], [Reference sync server][am-repo]
- **Whole-note conflict detection.** HTTP `If-Match` with an ETag lets a server reject a stale write with `412 Precondition Failed`. It detects a changed note even when the edits affect different parts of its text. The application still has to retain the rejected edit and decide how to reconcile it with the newer note. (Cited, high) [MDN source for If-Match][if-match]

## Market & Context

- Joplin already offers offline-first notes on iOS and sync through several providers. Notesnook offers an iOS client and publishes a self-hostable sync stack. These establish existing options for offline notes and self-hosted sync. They provide no household usage evidence and leave automatic merging of concurrent offline text edits unverified here. (Cited, high for the documented features) [Joplin][joplin], [Notesnook clients][notesnook], [Notesnook Sync Server][notesnook-sync]

## Data & Constraints

- **iOS background sync timing.** Apple's SDK says iOS schedules app refresh based on system conditions and app usage. A task's earliest start date provides a lower bound. Keeping kind2 online therefore does not guarantee iOS will sync the moment an inactive app regains connectivity. (Cited, high) [Apple iOS SDK, BGTaskRequest.h][ios-sdk]
- **Persistence across restart.** Loro Swift documents that received updates waiting on missing dependencies may need to be persisted alongside a consistent snapshot. This is a separate durability case from retaining edits authored offline on the device. (Cited, high) [Loro Swift][loro-swift], [Intake][intake]
- **Hosting.** The kind2 network inventory describes an existing Caddy reverse proxy. An October incident records a full root filesystem causing another service to fail and return HTTP 502. This is historical evidence of a shared-host failure mode. The proposed endpoint, current capacity, and client reachability have yet to be verified. (Cited, high for the historical incident) [kind2 network inventory][kind2-network], [October incident][kind2-incident]
- **Household privacy.** The constitution requires minimal data collection and retention, authorized disclosure to external services, and omission of private record contents from diagnostic logs by default. Display-name selection is a separate behavior from the open question of who may read or edit notes. (Cited, high) [Household Apps Constitution][constitution], [Intake][intake]

## Evidence Against the Idea

- **Existing products cover part of the request.** Offline notes and hosted sync already exist, and a self-hosted option is available. The intake provides no example where those products failed the household's workflow. (Cited, medium) [Joplin][joplin], [Notesnook Sync Server][notesnook-sync], [Intake][intake]
- **The value of automatic text merging is unmeasured.** If household members seldom edit the same note before syncing, preserving and surfacing conflicting whole-note drafts may cover the initial need with less complexity. This depends on actual habits and on how users expect overlaps to resolve. (Assumption, low. Conditional-write capability is documented in [MDN's If-Match source][if-match].)
- **The integration carries risk even with a small UI.** The Loro Swift bindings are experimental, and Automerge's Swift repository layer reports an unstable API. Preserving divergent drafts on two devices through a disconnect and process restart remains unverified for this app. (Cited, medium) [Loro Swift][loro-swift], [Automerge Swift repository layer][am-repo-swift]

## Gaps & Open Questions

- [NEEDS CLARIFICATION: What real household note should the first two devices share, what tools are used today, and how often do offline edits overlap?]
- [NEEDS CLARIFICATION: Which note actions belong in the skeleton, and what should users see when two edits overlap or one person deletes a note being edited elsewhere?]
- [NEEDS CLARIFICATION: Who can join, read, and edit, and where should the chosen display name appear?]
- [NEEDS CLARIFICATION: Is catch-up when the app is opened or foregrounded sufficient? What delay is acceptable while it stays in the background?]
- [NEEDS CLARIFICATION: What kind2 API hostname should be embedded, how will devices reach it away from home, and what data must survive a device or server restart?]
- [NEEDS CLARIFICATION: What iOS versions and expected note volumes need coverage? No two-device test, deployment, or client/server compatibility test has been run for this assessment.]

## Sources

Public GitHub sources were fetched over HTTPS with the connection pinned to a validated public address, without following redirects.

- [Loro][loro] (`github.com`, allowlisted)
- [Loro Swift][loro-swift] (`github.com`, allowlisted)
- [Loro Swift package manifest][loro-package] (`github.com`, allowlisted)
- [Automerge Swift][am-swift] (`github.com`, allowlisted)
- [Automerge Repo for Swift][am-repo-swift] (`github.com`, allowlisted)
- [Automerge Repo and reference sync server][am-repo] (`github.com`, allowlisted)
- [MDN source for HTTP If-Match][if-match] (`github.com`, allowlisted)
- [Joplin][joplin] (`github.com`, allowlisted)
- [Notesnook clients][notesnook] (`github.com`, allowlisted)
- [Notesnook Sync Server][notesnook-sync] (`github.com`, allowlisted)
- [Intake][intake] and [Household Apps Constitution][constitution] (local household repository)
- [BGTaskRequest.h][ios-sdk] (installed Apple iOS SDK)
- [kind2 network inventory][kind2-network] and [October incident][kind2-incident] (local infrastructure repository)

[intake]: intake.md
[constitution]: ../../memory/constitution.md
[loro]: https://github.com/loro-dev/loro
[loro-swift]: https://github.com/loro-dev/loro-swift
[loro-package]: https://github.com/loro-dev/loro-swift/blob/main/Package.swift
[am-swift]: https://github.com/automerge/automerge-swift
[am-repo-swift]: https://github.com/automerge/automerge-repo-swift
[am-repo]: https://github.com/automerge/automerge-repo
[if-match]: https://github.com/mdn/content/blob/main/files/en-us/web/http/reference/headers/if-match/index.md
[joplin]: https://github.com/laurent22/joplin
[notesnook]: https://github.com/streetwriters/notesnook
[notesnook-sync]: https://github.com/streetwriters/notesnook-sync-server
[ios-sdk]: /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/System/Library/Frameworks/BackgroundTasks.framework/Headers/BGTaskRequest.h
[kind2-network]: /Users/pablofernandez/infrastructure/machines/157.180.102.242-kind2/network.md
[kind2-incident]: /Users/pablofernandez/infrastructure/_reversa_bugs/purplepages-disk-full-2026-10-28.md
