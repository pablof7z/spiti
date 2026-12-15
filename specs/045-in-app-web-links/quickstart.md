# Quickstart Validation Guide: In-App Web Links (Mac Catalyst)

**Feature**: `045-in-app-web-links` | **Date**: 2026-12-15

## Prerequisites

- macOS with Xcode installed and `xcodegen` available on `PATH`.
- Repository root: `/Users/pablofernandez/Work/household`.
- Refer to [data-model.md](data-model.md) and [contracts/web-link-routing.md](contracts/web-link-routing.md) for the exact routing matrix and persistence schema.

## 1. Automated Verification Commands

```bash
# Regenerate Xcode project if files were added to apps/ios/Spiti/
xcodegen generate --spec apps/ios/project.yml

# 1) Static iOS / Mac Catalyst guardrails (no custom materials, no #available(iOS ...), pbxproj sync)
python3 apps/ios/scripts/check-ios-guardrails.py

# 2) Unit tests on Mac Catalyst (covers URL validation, layout persistence, lazy web pool, modifier routing)
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/WorkspaceLayoutTests \
  -only-testing:SpitiTests/WorkspaceWebLinkTests
```

## 2. Manual End-to-End Verification on Mac Catalyst

Launch Spiti+ (Mac Catalyst build) in a synthetic test household group containing a note with an `https://example.com` link, a `mailto:test@example.com` link, and a contact note with a Website property:

1. **Plain Click Stays External (FR-001, FR-005)**
   - Plain-click `https://example.com` in read mode, edit mode, and the contact Website property.
   - Expected: Default external browser opens; Spiti+ tab strip and split layout do not change.
   - Plain-click and `⌘+Click` `mailto:test@example.com`.
   - Expected: System mail handler is invoked; no in-app web pane is created.
2. **Modifier+Click & Context Menu (FR-002, FR-003, FR-004)**
   - `⌘+Click` `https://example.com` in a note.
   - Expected: A background tab with a globe icon appears immediately to the right of the active tab; focus stays on the note.
   - `⇧+Click` `https://example.com` in a note.
   - Expected: A vertical split pane opens to the right displaying `example.com` alongside the note.
   - Right-click `https://example.com` in read mode.
   - Expected: Context menu shows **Open in Split Right**, **Open in Split Below**, **Open in New Tab**, and **Open in Default Browser**.
3. **In-Pane Browsing, Header & Shortcuts (FR-006, FR-007, FR-008)**
   - Click a link inside `example.com` → navigates in place; Back (`⌘[`) and Forward (`⌘]`) work.
   - `⌘+Click` a link inside the web pane → opens background tab; `⇧+Click` → opens split pane right; `⌥+Click` → opens in default browser.
   - Click **Copy Link** → clipboard contains current URL. Click **Open in Browser** → current URL opens in default browser.
   - Press `⌥⌘←` / `⌥⌘→` to move focus between note and web panes, and `⌘W` to close the web pane.
4. **Persistence & Lazy Loading (FR-009, FR-010)**
   - Leave 1 note tab active, 1 split tab (note + web), and 1 background web tab. Quit and relaunch Spiti+.
   - Expected: All tabs and split ratios restore with saved titles/hosts in the tab strip; background web tab does not load until clicked.
5. **Offline / Error State (FR-011)**
   - Open `https://nonexistent.invalid` in a split pane.
   - Expected: Native error state appears with attempted URL, **Retry**, and **Open in Browser**.
6. **iOS Non-Regression (FR-012)**
   - Build Spiti+ for iOS Simulator and confirm no Mac-only web pane code compiles into iOS and existing iOS link tapping is unchanged.
