# Quickstart Validation: Member Mentions Tracking and Filtering

**Feature**: `044-member-mentions-filter`
**Date**: 2026-12-15

## Prerequisites

- Repository root: `/Users/pablofernandez/Work/household`
- Xcode / Simulator toolchain installed (`xcodebuildmcp`, `xcodegen`)
- Rust toolchain installed (`cargo test`)

## 1. Guardrails & Project Sync Check

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

Expected: exits `0` with all checks passing (including `pbxproj-in-sync` after adding `WorkspaceMentions.swift` and `single-mention-parser` if added).

## 2. iOS / Mac Catalyst Unit & Runtime Hierarchy Tests

Run `SpitiTests` covering:
- `WorkspaceMentionsTests`: plain-text `@Pablo` / `hello, @pablo,` / `(@Pablo)`, structured `[@Pablo](household-member:<uuid>)`, exclusions (emails `pablo@example.com`, URLs `https://example.com/@pablo`, inline code, fenced code blocks, non-member `@stranger`, hidden/inactive members, ambiguous first names).
- `SavedViewsTests`: `Mentions` filter (`in`, `notIn`, `exists`, `isEmpty`, `Me`), strict decoupling from `Assigned` (mention ≠ assigned, assigned ≠ mention), `Assigned: Me OR Mentions: Me` nested `All`/`Any`, page-to-todo mention inheritance, and `WorkspaceIndex.PageCache` invalidation on roster change.
- `MarkdownReadView` & `SegmentedEditorTests`: both structured and plain-text member mentions render with non-tappable mention styling (no `.link` URL attribute in read mode, excluded from `styledLinks` in edit mode).
- **Positive Runtime UIKit Hierarchy Test** (`SavedViewFilterEditorTests`): mounts the Mentions filter editor in a `UIHostingController` and asserts native `UISwitch` controls exist in the live UIKit view tree (zero hand-rolled toggle/list mimics).

```sh
xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  -only-testing:SpitiTests/WorkspaceMentionsTests \
  -only-testing:SpitiTests/SavedViewsTests \
  -only-testing:SpitiTests/SegmentedEditorTests
```

## 3. CLI Search Engine & Rust Daemon Parity Tests

Rebuild `spiti-search-engine` and run both Swift search-engine tests and Rust/Python CLI tests:

```sh
apps/backend/scripts/build-search-engine.sh
swift test --package-path build/spiti-search
cargo test --locked --workspace
python3 apps/backend/tests/search_cli.py
```

Expected:
- `spiti search` with `["mentions", "in", ["current_user"]]` matches both structured `[@Pablo](household-member:<uuid>)` and plain-text `hello, @Pablo` notes.
- `spiti search` with `["assigned", "in", ["current_user"]]` excludes notes that only mention `@Pablo` without explicit assignment.

## 4. Visual Simulator Review (Light, Dark, Accessibility Type)

Launch on a dedicated iPhone simulator (and Mac Catalyst) with synthetic household members (`Pablo`, `Eleni`):
1. Open a note with structured `@Pablo`, plain `hello, @Pablo`, and page link `@Questions Import`. Verify both `@Pablo` mentions appear styled identically and are non-tappable in both read and edit modes, while `@Questions Import` remains tappable.
2. Open Search, type `@Pablo`, verify matching notes appear.
3. Open Filter → **Mentions**, toggle `Current user` and save as a Saved View; verify live sidebar count and unread indicator.
4. Verify **Assigned: Current user** excludes mention-only notes.
5. Verify Light, Dark, and Accessibility XXXL Dynamic Type without clipped controls.
