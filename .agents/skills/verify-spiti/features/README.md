# Spiti+ verification map

This directory is the maintained source for verifying the user-facing behavior and performance invariants of Spiti+ on iOS 26 and Mac Catalyst, and for checking Android interoperability on M1. Read this index before driving the app, then follow the matching feature file as the recipe.

## Baseline preconditions

- Ensure `build/notes-peer/NotesPeer/Package.swift` exists (built via `apps/ios/scripts/build-notes-peer.sh` or symlinked in a worktree).
- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` and confirm exit code `0`.
- Use isolated storage (`SPITI_UI_REVIEW_ID=<UUID>` for Debug UI runs; dedicated `-derivedDataPath /tmp/verify-spiti-dd`).
- Never read-write or target `~/Library/Containers/app.pfer.spiti/`. For large-workspace benchmarks, create an isolated read-only copy with `verify-spiti.sh snapshot-db`.
- Never run against a shared or user-owned Spiti+ app instance.

## Driving conventions

- Start every recipe from a passing `doctor` check.
- Drive features with `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive <feature> [--platform ios|mac] [--config Debug|Release]`.
- Prefer Release configuration (`--config Release`) when reporting latency numbers; use Debug for fast iteration and UI review scenarios.
- Prefer stable accessibility identifiers (`note-edit-toggle`, `note-actions`, `settings-devices-row`, `settings-appearance-row`) and accessible names over screen coordinates.
- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` after every run. Never delete `/tmp/verify-spiti-evidence/`.

## Proof and skip reporting

- Every run writes `summary.json`, `xcodebuild.log`, `guardrails.log`, and `nsfontmanager-check.log` to `/tmp/verify-spiti-evidence/<timestamp>-<feature>/`.
- Performance claims must include the exact `PERF_BENCHMARK_*` line, build configuration (`Debug` vs `Release`), and platform (`ios` vs `mac`).
- Report any skipped platform or unreachable UI entry point with the attempted command and unmet precondition; never report a skipped entry point as verified.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order:

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify-spiti.sh` starts with `Preconditions:` and uses labeled bullets pairing each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

## Features

- [Prose typing](./prose-typing.md) covers fast-burst plain-ASCII prose typing on Mac Catalyst and iPhone Simulator, native fast-path styling parity, persist coalescing, and `NSFontManager` safety.
- [Code-block typing](./code-block-typing.md) covers Spec 043 fenced code-block live syntax highlighting, typing inside 60-line blocks, `CodeSyntaxHighlighter` cache hits, and read-mode code cards.
- [Tree and view switching](./tree-and-view-switching.md) covers sidebar tree note switching, Read-mode coalesced `UITextView`, and Saved Views (`Todos`, `Calendar`, `Contacts`) including large-workspace snapshot isolation.
- [Inlined Todo Views](./inlined-views.md) covers `` ```spiti-view `` fenced blocks embedding live, bounded Todo Saved Views (`.nested`, `.grouped`, `.list`) inside regular notes, live checkbox toggling, **Full View** navigation, and `InlineViewBlockEditorSheet`.
- [Split panes](./split-panes.md) covers Mac Catalyst recursive split panes and tabs, sibling `UINavigationBar` structural identity, and scoped `todosRevisionTick` / `linkMetadataTick` updates.
- [Command palette](./command-palette.md) covers the `⌘P` native Command Palette sheet, contextual active-note/workspace/Mac-pane commands, fuzzy matching, MRU recency, and clipboard path/link formatting.
- [Archive items](./archive-items.md) covers Spec 046 recursive frontmatter archiving (`archived: true`), trailing `Archive` swipe actions on read-view link lists, default exclusions across all listings/search/filters, explicit `Exclude`/`Include`/`Only` archive filters, `(Archived)` titles, and `Unarchive` / archived-ancestor navigation.
- [Hidden paths](./hidden-paths.md) covers per-path `Settings → Advanced → Hide Path` (`"hidden": true` in `.settings.json` / `local-settings.json`), recursive exclusion from sidebar, Quick Open, Search, pickers, and directory cards while preserving pinned views, and `Show Hidden Paths` toggles (`⇧⌘.`, sidebar header, Quick Open, Command Palette, Group Settings).
- [Android and iPhone parity](./android-iphone-parity.md) covers the shared fixtures, Android emulator app and provider suites, and real mobile peer exchange and pairing.
