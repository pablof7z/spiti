# Spiti+

## Git delivery

- Fetch `origin/master` before starting work. Use a separate worktree when the shared checkout has overlapping edits.
- Commit and push your own verified changes promptly. Land ready PRs on `master` so the M1 can test them. Use the same Git remote for fixes developed on the M1.
- Remove worktrees with `tools/worktree-rm <path>` so their Bazel output bases are expunged instead of orphaned.

## Host Rust

- Build host Rust with `tools/bazelw build //...` and run every host Rust test binary with `tools/bazelw test //...`.
- Check Rust formatting with `tools/bazelw build --config=fmt-check //...`. Do not add Cargo build, test, lint, formatting, install, or release commands for host Rust.
- `rules_rust` is pinned to 0.75.0 and Rust to 1.99.1. Keep `Cargo.toml` and `Cargo.lock`; crate_universe reads the lockfile.
- Mobile Rust cross-compilation is not migrated yet. Keep `apps/ios/scripts/build-notes-peer.sh`, its UniFFI generation, and future Android `cargo-ndk` builds on Cargo until the Apple and Android rules_rust toolchains, native-library packaging, generated bindings, xcodegen, and the Xcode project move together.

## Spiti+ for Android

- Run all Android test builds, JVM tests, emulator and device tests, and USB deployments on the M1 laptop. Use the Android section of `~/.agents/skills/m1-simulator-tests/SKILL.md` for the tested SSH, Gradle, emulator, and Daylight workflow.
- Run `python3 apps/android/scripts/check-android-guardrails.py` locally before committing Android changes. Rebuild `libnotes_peer.so` and the Kotlin bindings on M1 with `apps/android/scripts/build-notes-peer.sh` whenever `crates/notes-peer` changes.
- Push the revision to this repository's `origin` and fetch it on M1 before testing. Use synthetic data for UI and cross-client tests. Include the commit, target device and Android API, and results when reporting verification.

## Spiti+ for iOS

- Read the [feature spec](specs/002-collaborative-ios-notes/spec.md) and [native UI guide](apps/ios/DESIGN.md) before changing screens or flows. Identify the household member's task, the entry point, what they need to know or do next, and any affected failure or offline states.
- Use [UX Heuristics](.agents/skills/ux-heuristics/SKILL.md) when shaping or reviewing a user flow. Use [iOS HIG Design](.agents/skills/ios-hig-design/SKILL.md) when choosing or reviewing native screen patterns. Apply the checks that fit the task and report what you observed. Use the feature spec for product decisions and Apple's current guidance for platform decisions.
- Start with the guide's SwiftUI patterns. Before adopting an unfamiliar control, modifier, symbol, or material, check Apple's HIG and API availability for the affected devices and the deployment target in `apps/ios/project.yml`.
- Run the [UI review](apps/ios/DESIGN.md#review-a-running-build) on a simulator with synthetic data. Look at the actual screenshots and exercise the changed interaction. Report the scenario, device, OS, appearance, type size, and relevant gaps.
- Edit [project.yml](apps/ios/project.yml) for target, scheme, and source membership changes. Regenerate the checked-in Xcode project with `xcodegen generate --spec apps/ios/project.yml` from the repository root.
- For disposable local Xcode builds and tests, use `tools/xcode-verify <xcodebuild-args...>` as the default instead of raw `xcodebuild ... -derivedDataPath ...`. It allocates an isolated per-run DerivedData directory and deletes it on success, failure, or interruption without touching concurrent runs, explicitly retained `-resultBundlePath`/review outputs, release archives, or remote M1 simulator workflows.
- Run `python3 apps/ios/scripts/check-ios-guardrails.py` locally before committing iOS changes (same check runs in `.github/workflows/notes-peer.yml`).

## Rule Enforcement Table

| Rule | Enforced by |
| --- | --- |
| Target iOS 26.0+ directly (no `#available(iOS ...)` fallbacks) | `check-ios-guardrails.py` (`no-ios-availability-guard`) + CI `ios-guardrails` |
| Use native `UIToolbar`, `.toolbar`, and `Menu` (no `.ultraThinMaterial`/`.thinMaterial` fake chrome) | `check-ios-guardrails.py` (`no-custom-material-chrome`) + CI `ios-guardrails` |
| Do not re-introduce `BlockNoteEditor`, Outline Mode, `MarkdownReadView`/`EditorInteractionMode`, attached views (`SavedViewDest`, `personal-views.json`), or the `...` Properties menu item | Architecture (deleted in `92aa59c`, `7f539ed`, `9c979ff`, `e98cb43`) + `check-ios-guardrails.py` (`no-legacy-editor-or-outline`) & `check-android-guardrails.py` (`no-deleted-attached-views`) + CI |
| Do not add or keep `Legacy*` decode shims or Swift-Codable `_0` serializers; migrate callers to canonical schemas and delete old formats in the same wave | Architecture + `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-legacy-shims`) + CI |
| Views are ordinary notes at paths (`type: view`), never "Saved Views", attached frontmatter overlays, or hardcoded `views/*.md` routes (`WorkspaceView`, `ViewDocument`, `ViewEvaluator`) | Architecture + `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-legacy-view-concepts`) + CI |
| Do not add ad-hoc `.md`-appending view path normalization (`normalizedViewPath`); resolve paths through `LogicalPathCatalog` / `WorkspacePath.Catalog` | Architecture + `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-adhoc-view-path-normalization`) + CI |
| Keep Segmented editor state in `SegmentedEditorSession` and Markdown parsing behind `SegmentedDocumentCodec` | Architecture (`3529013`) + `check-ios-guardrails.py` (`single-codec-boundary`) + CI |
| Parse/style hashtags only via `WorkspaceHashtags.spans(in:)` | `check-ios-guardrails.py` (`single-hashtag-parser`) + `SegmentedEditorTests` + CI |
| Never call synchronous `reconcileFolder()`/`refreshFolder()` from live UI/coordinator code (use `scheduleReconcileFolder()` / `reconcileFolderAsync()`) | `check-ios-guardrails.py` (`no-sync-reconcile-on-main`) + CI `ios-guardrails` |
| Never call `uiView.sizeThatFits(...)` inside `UITextView` `UIViewRepresentable.sizeThatFits` (use `layoutManager.ensureLayout(for:)` + `layoutManager.usedRect(for:)` + height caching) | `check-ios-guardrails.py` (`no-uitextview-sizethatfits`) + CI `ios-guardrails` |
| Never use `AnyView` in `WorkspaceSplitTreeView.swift` (use concrete recursive `SplitNodeView`) | `check-ios-guardrails.py` (`no-anyview-in-split-tree`) + CI `ios-guardrails` |
| Never call `.sync_all()` on recoverable `.md` mirror files in `crates/notes-peer/src/markdown.rs` (SQLite WAL + `file_projection.pending` is authoritative) | `check-ios-guardrails.py` (`no-mirror-fullfsync`) + CI `ios-guardrails` |
| Never construct `NoteSummary(...)` in `WorkspaceSidebarTree.swift` (use `NoteSummary.explicitTitle(from:)`) | `check-ios-guardrails.py` (`no-notesummary-in-sidebar-signature`) + CI `ios-guardrails` |
| Key `TodosView` on `store.todosRevisionTick` (never raw `store.revisionTick`) | `check-ios-guardrails.py` (`no-raw-revisiontick-in-read-or-todos`) + CI `ios-guardrails` |
| Attach SwiftUI `.inspector(isPresented:)` inside `NavigationSplitView`'s `detail:` column or inside `NavigationStack` (never on an outer wrapper or detached `splitDetailContent`) | `check-ios-guardrails.py` (`no-outer-inspector-on-navigation`) + CI `ios-guardrails` |
| Use `Label("<Title>", systemImage: ...)` (never bare `Image(systemName:)`) in SwiftUI `.toolbar` buttons/menus so Mac Catalyst `>>` overflow menus never render blank rows | Typed `toolbarLabel(_:systemImage:)` in `SegmentedNoteEditor.swift` + `check-ios-guardrails.py` (`toolbar-buttons-use-label`) + CI `ios-guardrails` |
| Keep `showWritingTools(_:)` short-circuited in `SegmentedProseTextView.swift` and `FSEventStreamCreate` in `NotesFolder.swift` (`FolderWatcher`) on Mac Catalyst | `check-ios-guardrails.py` (`mac-catalyst-typing-perf-guards`) + CI `ios-guardrails` |
| Keep `apps/ios/Spiti.xcodeproj/project.pbxproj` in sync with `apps/ios/project.yml` and `.swift` files | `check-ios-guardrails.py` (`pbxproj-in-sync`) + CI `ios-guardrails` |
| Keep global `AccentColor` neutral monochrome and reserve `Color.spitiAccent` (Hearth Terracotta) for primary action buttons (never switches, icons, labels, dropdowns, or toolbar filters) | `check-ios-guardrails.py` (`neutral-global-accent-color`) + CI `ios-guardrails` |
| Keep all `README.md` special-casing strictly inside `apps/ios/Spiti/WorkspacePath.swift` (use `LogicalPathCatalog` / logical paths everywhere else; never synthesize `.../README.md` paths in UI/index/sidebar code) | `check-ios-guardrails.py` (`no-readme-outside-path-layer`) + CI `ios-guardrails` |
| Keep catalog decodes sublinear (no O(N²) `Catalog::load` in per-item/per-room loops), keep `reconcile_folder()` strictly idempotent across all file types, and yield `LocalNotes.store` mutex across chunks | `crates/notes-peer/tests/scaling_invariants.rs` (`perf_counters`) + CI `rust` (`tools/bazelw test //...`) |
| Never drop concurrent external edits during background folder reconciliation or trigger `FolderWatcher` on staging dotfiles | `SpitiTests/WorkspaceStoreTests.swift` |
| Preserve Markdown round-trip, bullet/heading edits, lead notes, and hidden leaf todo tree items | `SpitiTests/SegmentedEditorTests.swift` |
| Never add or leave behind `legacy` / backwards-compatibility shims, old-format decode fallbacks, or compat wrappers — encountering `legacy` triggers **immediate cleanup** (migrate callers and delete in the same wave) | `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-new-legacy-compat` ratchet) + CI + `.agents/skills/verify-spiti/scripts/verify-spiti.sh` + `.agents/skills/speckit-maintain-verification/SKILL.md` |
| Do not re-introduce note/path lock mode (`isLocked`, `locked_by`, `settingLocked`, `canBeUnlocked`) | Architecture (deleted in `2fe95a5`) + `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-note-lock-mode`) + CI |
| Keep filesystem-like note metadata (`created_at`, `created_by`, `updated_at`, `updated_by`) in Loro (`PeerNote` / `crates/notes-peer/src/history.rs::extract_note_metadata`), never stamped or edited in YAML frontmatter | Architecture (`1f5471e`, `d4a7667`) + `check-ios-guardrails.py` & `check-android-guardrails.py` (`no-frontmatter-filesystem-metadata`) + CI |
| Do not hardcode frontmatter property key-name skips in `crates/notes-peer/src/search_index.rs` | `check-ios-guardrails.py` (`no-hardcoded-property-skips`) + `crates/notes-peer:unit_test` + CI |
| Audit plans and diffs against the 6-point hostile architecture & SRP gate (hardcoded exceptions, layer/opaque-boundary leaks, dual-path shims, wrong owner, YAGNI-from-examples, duplicated mechanisms) | `.specify/extensions/architecture-audit/` (`after_plan`, `after_implement`, `after_converge`, priority 5) + `/architect` |
| Keep `.agents/skills/verify-spiti/` feature map and harness in sync after UI/perf feature waves | `.agents/skills/speckit-maintain-verification/SKILL.md` (`after_implement` / `after_converge` hook, priority 15) |
| Commit and push verified changes promptly; always leave main checkout on `master == origin/master` | `.agents/skills/speckit-ship-verify/SKILL.md` + agent workflow discipline |
