# Quickstart Validation Guide: Layered Appearance Settings

**Feature**: `031-layered-appearance-settings`  
**Date**: 2026-12-13

## Prerequisites

- Rust toolchain (`rust-toolchain.toml`) and Cargo
- Xcode / `xcodegen` / `xcodebuild` targeting iOS 26.0+ and Mac Catalyst
- Simulator UUID (`$NOTES_SIMULATOR_ID`) for iOS UI review

## 1. Rust Sync & CRDT Verification

Run the `notes-peer` test suite to verify `SETTINGS_ROOM` + per-directory `.settings.json` persistence, validation, tombstoning/pruning, folder reconciliation, and peer-to-peer CRDT convergence:

```bash
cargo test -p notes-peer
```

Expected: All existing and new per-directory `.settings.json` tests pass, including concurrent edits to `/.settings.json` and `/path1/.settings.json` converging cleanly, empty `{}` objects deleting the file/room, and `.settings.json` never leaking into `CATALOG_ROOM` or `ASSETS_ROOM`.

## 2. Rebuild UniFFI XCFramework (after Rust changes)

```bash
apps/ios/scripts/build-notes-peer.sh
```

## 3. Swift Unit Tests & iOS Guardrails

Regenerate the Xcode project if new `.swift` files were added, verify guardrails, and run `SpitiTests`:

```bash
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```

Run `LayeredSettingsTests` (covering every precedence rule from [data-model.md](data-model.md) and auto-pruning rules from [contracts/layered-settings.md](contracts/layered-settings.md)):
- App-level `default` (unset) + shared `/` `mono` → `mono`
- App-level `serif` + shared `/` `mono` → `serif`
- Shared `/` `mono` + shared `/path1` `default` → `/path1/path2/path3/file.md` resolves to `default`
- Personal `/path1` `serif` + shared `/path1/path2` `mono` → `/path1/path2/file.md` resolves to `mono` (deeper wins)
- Personal `/path1/path2` `serif` + shared `/path1/path2` `mono` → `/path1/path2/file.md` resolves to `serif` (personal beats shared at same depth)
- Auto-pruning: changing `/path1/path2` back to inherited value removes the key for both shared and personal scopes; changing `/path1` afterward cascades to `/path1/path2`
- Unknown keys in shared `SettingsNode` survive font updates and pruning
- Missing custom font falls back safely without mutating stored settings

## 4. End-to-End UI & Visual Review

1. Launch Spiti+ on iOS Simulator (and Mac Catalyst for `PT Mono` verification).
2. Open **Settings → Appearance**, pick **Serif** (or **PT Mono** on Mac), dismiss Settings, and confirm the open note renders in the chosen font in both `.reading` and `.editing` modes (including headings and checklist rows, while inline code stays monospace).
3. Reset app-level font to **System Default**.
4. Open **Settings → Groups → [Active Group] → Appearance**, set **Everyone in Group** to **Monospace**, and confirm notes across the group render in Monospace.
5. Open a folder/note context menu → **Appearance…**, set **Everyone in Group** to **System Default**, and confirm descendant notes render in System Default.
6. On a deeper child note, open `[...]` → **Appearance…**, select **Only for Me**, set **Serif**, and verify only that subtree renders in Serif; then switch it back to **System Default** and verify the personal override is pruned (showing `"Inherited"` with no active override).
7. Verify light mode, dark mode, and Accessibility Dynamic Type (`accessibility-extra-extra-extra-large`) via `apps/ios/DESIGN.md#review-a-running-build`.
