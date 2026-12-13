# Quickstart Validation Guide: Saved Search Views

**Feature**: `034-saved-search-views` | **Date**: 2026-12-13

## Prerequisites
- Xcode with iOS 26 SDK and Mac Catalyst support
- `xcodegen` installed (`brew install xcodegen`)
- Worktree or checkout on branch `034-saved-search-views`

## 1. Regenerate Xcode Project & Run Guardrails
```sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```
Expected: `Spiti iOS guardrails passed.`

## 2. Run Swift Unit Tests (Mac Catalyst)
```sh
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests
```
Expected: All existing tests plus `SavedViewsTests` pass, covering:
- Recursive `All`/`Any` predicate evaluation (including complex nested `created_at <= TODAY - 7 days OR due >= TODAY + 7 days`, `tags in ["a","b"] AND tags not in ["c","d"]`, `assigned in [current_user, unassigned]`, path prefix matching)
- Pre-seeded default views (`Todos`, `Calendar`, `Contacts`) and deletion persistence (`saved_views_seeded`)
- Group (`.settings.json` preserving `appearance` & `auto_hide_properties`) + Personal (`personal-views.json`) persistence
- Dynamic `current_user` resolution across different household members
- Sidebar matching-item counter and unread indicator (`SeenChangeStore`) calculation
- `created_at` stamping on newly created notes and graceful handling when absent on older notes
- Todo layouts (`nested`, `grouped`, `list`)

## 3. Run Compact iPhone Simulator Build & UI Verification
```sh
xcodebuildmcp simulator list
xcodebuildmcp simulator build-and-run --configuration Debug --simulator-id "$NOTES_SIMULATOR_ID"
```
Verify visually via screenshots and UI snapshot in Light, Dark, and Accessibility XXXL:
1. No bottom tab bar on iPhone; app opens on `Home` with leading sidebar button and trailing 1-tap Search button.
2. Sidebar drawer displays `Home`, `Agent`, `Views` (`Todos`, `Calendar`, `Contacts`), `Pinned`, and `Notes`.
3. Tapping Search opens clean Tier 1 UI (no operators), filtering `#marina` works in ≤2 taps.
4. Opening Filter -> saving a custom view ("Pin for everybody" / "Pin for me") pins it under `Views` with live count and unread dot.
5. Switching Todo view between `Nested`, `Grouped`, and `List` renders all three layouts cleanly.
