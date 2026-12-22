# Spiti+

## Git delivery

- Fetch `origin/master` before starting work. Use a separate worktree when the shared checkout has overlapping edits.
- Review and verify changes in an isolated branch when needed, then land them directly on `master` and push promptly. Use the same Git remote for fixes developed on the M1. Keep branches for work awaiting review or verification without opening a pull request.
- Remove worktrees with `tools/worktree-rm <path>` so their Bazel output bases are expunged instead of orphaned.

## Host Rust

On M3, the Android `apps/android/gradlew` entry point also uses the shared workload queue for build and test work.

- Build host Rust with `tools/bazelw build //...` and run every host Rust test binary with `tools/bazelw test //...`.
- On M3, `tools/bazelw` submits `build`, `coverage`, `fetch`, `mobile-install`, `test`, and `vendor` to `~/.local/bin/workload-queue` before checking free space on the output-base volume. `run` submits through the same queue with terminal input enabled. For agent builds, provide the actual task with `WORKLOAD_QUEUE_TITLE` or the agent's Mosaico session title, and the per-command purpose with `WORKLOAD_QUEUE_REASON`. Warm output bases require 40 GiB free and cold bases default to 60 GiB. Cleanup and inspection remain available below the reserve. `SPITI_BAZEL_SKIP_DISK_CHECK` only skips the disk check. Run the wrapper directly so it can acquire the slot itself.
- Check Rust formatting with `tools/bazelw build --config=fmt-check //...`. Do not add Cargo build, test, lint, formatting, install, or release commands for host Rust.
- Keep `Cargo.toml` and `Cargo.lock` in sync; `MODULE.bazel` and `rust-toolchain.toml` are authoritative for `rules_rust` and Rust toolchain pins (`crate_universe` reads `Cargo.lock`).
- Mobile Rust cross-compilation is not migrated yet. Keep `apps/ios/scripts/build-notes-peer.sh`, its UniFFI generation, and future Android `cargo-ndk` builds on Cargo until the Apple and Android rules_rust toolchains, native-library packaging, generated bindings, xcodegen, and the Xcode project move together.

## Spiti+ for Android

- Run all Android test builds, JVM tests, emulator and device tests, and USB deployments on the M1 laptop. Use the Android section of `~/.agents/skills/m1-simulator-tests/SKILL.md` for the tested SSH, Gradle, emulator, and Daylight workflow.
- Use `~/Work/household` as the Git anchor on M1. Put disposable Android worktrees and native and Gradle build output outside the mirrored `~/Work` tree. Copy test reports, screenshots, and delivery artifacts to the retained evidence location before removing the worktree.
- Run `python3 apps/android/scripts/check-android-guardrails.py` locally before committing Android changes. Rebuild `libnotes_peer.so` and the Kotlin bindings on M1 with `apps/android/scripts/build-notes-peer.sh` whenever `crates/notes-peer` changes.
- Push the revision to this repository's `origin` and fetch it on M1 before testing. Use synthetic data for UI and cross-client tests. Include the commit, target device and Android API, and results when reporting verification.

## Spiti+ for iOS

- Read the [feature spec](specs/002-collaborative-ios-notes/spec.md) and [native UI guide](apps/ios/DESIGN.md) before changing screens or flows. Identify the household member's task, the entry point, what they need to know or do next, and any affected failure or offline states.
- Use [UX Heuristics](.agents/skills/ux-heuristics/SKILL.md) when shaping or reviewing a user flow. Use [iOS HIG Design](.agents/skills/ios-hig-design/SKILL.md) when choosing or reviewing native screen patterns. Apply the checks that fit the task and report what you observed. Use the feature spec for product decisions and Apple's current guidance for platform decisions.
- Start with the guide's SwiftUI patterns. Before adopting an unfamiliar control, modifier, symbol, or material, check Apple's HIG and API availability for the affected devices and the deployment target in `apps/ios/project.yml`.
- Run the [UI review](apps/ios/DESIGN.md#review-a-running-build) on a simulator with synthetic data. Look at the actual screenshots and exercise the changed interaction. Report the scenario, device, OS, appearance, type size, and relevant gaps.
- Route routine iOS simulator testing to M1. When review needs to run on M3, follow “M3 interactive review” in `~/.agents/skills/m1-simulator-tests/SKILL.md`. Resolve the shared device by exact name and hold its review lease through evidence capture and shutdown. Tests that need a fresh or extra simulator belong on M1.
- Edit [project.yml](apps/ios/project.yml) for target, scheme, and source membership changes. Regenerate the checked-in Xcode project with `xcodegen generate --spec apps/ios/project.yml` from the repository root.
- For disposable local Xcode builds, tests, benchmarks, and signed Mac/iPhone delivery builds, use `tools/xcode-verify [--export-product <rel>=<dest>] <xcodebuild-args...>` instead of raw `xcodebuild ... -derivedDataPath ...`. It serializes concurrent local runs through a 1-slot `flock` queue, caps `-jobs`, disables throwaway index-store writes (`COMPILER_INDEX_STORE_ENABLE=NO`), shares SPM checkouts, prunes unretained internal `Logs/`, and reuses a single bounded warm DerivedData slot (`--clean` to reset; `--export-product` APFS-clones signed `.app` bundles under the lock) without touching explicitly retained `-resultBundlePath`/review outputs, TestFlight `.xcarchive` exports, or remote M1 cross-platform simulator workflows.
- On M3, heavy `tools/xcode-verify` invocations and standalone NotesPeer XCFramework builds require the installed `~/.local/bin/workload-queue`. The wrapper waits for global admission before taking the local lock and keeps admission through verification, export, and cleanup. Warm slices require 40 GiB free on the cache volume and cold starts default to 60 GiB.
- Run `python3 apps/ios/scripts/check-ios-guardrails.py` locally before committing iOS changes (same check runs in `.github/workflows/notes-peer.yml`).

## Enforcement & Process Gates

| Rule | Enforced by |
| --- | --- |
| iOS/Rust/plugin static guardrails (native UI, neutral accent, path boundaries, zero legacy shims, deleted subsystems, `pbxproj` sync for `Spiti`/`SpitiTests`/`SpitiUIReviewTests`) | `python3 apps/ios/scripts/check-ios-guardrails.py` (local + CI `ios-guardrails`) |
| Android static guardrails (path layer, zero legacy shims, Loro metadata, no `Saved View` terminology) | `python3 apps/android/scripts/check-android-guardrails.py` (local + CI `android-guardrails`) |
| Views are called "View" / "Views" (never "Saved View", `SavedQuery*`, or `saved-view-*`) across iOS, Android, backend, `DESIGN.md`, and `.agents/skills/` | `no-saved-view-terminology` in `check-ios-guardrails.py` & `check-android-guardrails.py` (local + CI) |
| `Spiti`, `SpitiTests`, and `SpitiUIReviewTests` compile cleanly after pushes to `master` that affect those targets | `.github/workflows/notes-peer.yml` (`apple-framework`: `build-for-testing` for `Spiti` & `SpitiUIReview`) |
| Every `-only-testing` selection in a targeted run has at least one passing test in the Xcode result bundle | `tools/xcode-verify` (including `test-without-building`) + `python3 -m unittest discover -s tools -p test_xcode_verify.py` (local and CI `ios-guardrails`) |
| Rust scaling, idempotency, and formatting invariants | `crates/notes-peer/tests/scaling_invariants.rs` (`tools/bazelw test //...` + `--config=fmt-check`, local + CI `rust`) |
| `#[derive(uniffi::Error)]` enums never name a field `message` (Kotlin `Throwable.message` collision; use `detail: String`) | `no-uniffi-error-message-field` in `check-ios-guardrails.py` & `check-android-guardrails.py` (local + CI) |
| Compiled `SpitiUIPlugin`s are active app-wide (no per-group enable toggles), zero-config plugins return `nil` from `appSettingsEntry(context:)`, and plugin Settings views never duplicate Nostr relay/signing-key config (owned by Settings → Nostr) | `no-per-group-plugin-enablement` + `no-duplicate-nostr-plugin-settings` in `check-ios-guardrails.py` & `check-android-guardrails.py` (local + CI) + `SpitiPluginKit` (`SpitiPlugin.swift`) + `SpitiTests/PluginHostTests.swift` |
| Zoomable diagram/media viewers use `MermaidViewportCamera` or `UIScrollView` inside `.fullScreenCover` (never `ScrollView` + `.scaleEffect(zoomScale)`) | `no-scrollview-scaleeffect-zoom` in `check-ios-guardrails.py` (local + CI) |
| UI workspace link opening routes through `WorkspaceNavigator.openWorkspaceLink(...)` (never calling `resolveWorkspaceLink` directly or passing a redundant `isExternal: Bool`) | `no-duplicate-workspace-link-routing` in `check-ios-guardrails.py` (local + CI) + `(String) -> Void` callback type |
| The pinned sidebar review opens the existing linked note and the intended descendant, and verifies that Settings opens | `WorkspacePath.relativeLink` in the fixture + `BlockWorkspaceWorkflowTests/testFollowingLinkOutsidePinnedProjectRestoresWorkspaceTree` and `testPinnedHoistHeaderElidedBreadcrumbsAndTopSettings` |
| Item ordering across Views, Search, sidebar subtrees, folder link lists, and Todos uses the standalone `SortSpec` + `ItemSorter` primitive (`apps/ios/Spiti/SortSpec.swift`), never parallel per-surface sort types (`ViewSort`, `FolderSortSetting`, `TodoSortOption`) | `no-parallel-sort-types` in `check-ios-guardrails.py` (local + CI) + `SpitiTests/SortSpecTests.swift` |
| Frontmatter property kinds use `PropertyType` + `PropertyRegistry` (`apps/ios/Spiti/PropertyRegistry.swift`), never hardcoded `BuiltInField`/`PersonField`/`WorkspaceCalendarItemKind` wrappers | `no-hardcoded-frontmatter-property-kinds` in `check-ios-guardrails.py` (local + CI) |
| Block/embed insertion commands belong in `CommandTarget.swift` + `KeymapStore.swift` + `SpitiCommands.swift` / Command Palette, never in `PathOverflowMenu` / note actions `[...]` | `no-insert-actions-in-note-overflow` in `check-ios-guardrails.py` (local + CI) |
| `PathOverflowMenu`'s Properties item is always labeled `"Properties"` (never `"Show Properties"` / `"Hide Properties"`, and never threading `isPropertiesPresented` into `PathOverflowMenu`) | `no-dynamic-properties-menu-label` in `check-ios-guardrails.py` (local + CI) + `BlockWorkspaceWorkflowTests/testNoteOverflowMenuOmitsInsertInlineViewAndShowsPropertiesLabel` |
| Path Settings sidebar Sort section is scoped to folders via `PathSettingsSectionItem.folderSidebarSortSection(store:sync:target:)` (returns `nil` for leaf notes; never unconditional `noteSortSection(`) | `no-unconditional-note-sort-section` in `check-ios-guardrails.py` (local + CI) + `PathShellTests/testFolderSidebarSortSectionOnlyAppearsForFoldersAndPreservesSidebarSort` |
| Launcher session state uses `@Observable LauncherSessionController` (decoupling `isOpen` from `presentation` and freezing late writes on dismissal; deleted value-type `LauncherSessionState`) | Type system (`LauncherSessionState` deleted in `CommandTarget.swift`) + `LauncherTests/testLauncherSessionControllerDismissalFreezesSnapshotAndIgnoresLateBindingWrites` |
| Open-loop perf drivers in `tools/perf/driver/` never query `kAXFrontmostAttribute` via synchronous `AXUIElementCopyAttributeValue` IPC (use non-blocking `CGWindowListCopyWindowInfo`) | `no-ax-frontmost-ipc-in-perf-drivers` in `check-ios-guardrails.py` (local + CI) |
| iOS and Mac feature drives use the managed Xcode runner and retain the XCTest result bundle | `verify-spiti.sh drive` invokes only `tools/xcode-verify` in its Apple test path |
| Sidebar menu and pinned-link tests verify the destination note through its existing body text | `BlockWorkspaceWorkflowTests.assertOpenedNote(in:containing:)` |
| Core path, link, and shell files never hardcode plugin IDs or URL schemes (`"tts29"`, `"mosaico"`, `"terminal"`, `"pad"`); route through `SpitiPluginKit` protocols and `notes_peer::logical_path::is_external_url` | `no-hardcoded-plugin-ids-in-core` in `check-ios-guardrails.py` (local + CI) |
| High-frequency plugin host state (sidebar accessories, link presentations) never uses `@Published` on `SpitiPluginHost` (must use non-`@Published` publisher/invalidator observed in an isolated leaf view), and test/benchmark env flags are never read inside `SpitiPluginHost` or `plugins/` (inject via composition boundary) | `no-published-high-freq-plugin-host` + `no-plugin-env-isolation-leak` in `check-ios-guardrails.py` (local + CI) + `SpitiTests/PluginHostTests.swift` |
| iOS store & editor behavioral invariants | `SpitiTests/WorkspaceStoreTests.swift`, `SpitiTests/SegmentedEditorTests.swift`, `SpitiTests/TodosTests.swift` |
| Audit plans and diffs against the 6-point hostile architecture & SRP gate (hardcoded exceptions, layer/opaque-boundary leaks, dual-path shims, wrong owner, YAGNI-from-examples, duplicated mechanisms) | `.specify/extensions/architecture-audit/` (`after_plan`, `after_implement`, `after_converge`, priority 5) + `/architect` |
| Keep `.agents/skills/verify-spiti/` feature map and harness in sync after UI/perf feature waves | `.agents/skills/speckit-maintain-verification/SKILL.md` (`after_implement` / `after_converge` hook, priority 15) |
| Commit and push verified changes promptly; always leave main checkout on `master == origin/master` | `.agents/skills/speckit-ship-verify/SKILL.md` + agent workflow discipline |
