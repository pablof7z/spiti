# Quickstart Validation: Mac Hover Action Preview

## Prerequisites

- Repo checked out on `060-mac-hover-action-preview` (or merged `master`).
- Xcode installed for Mac Catalyst and iOS unit tests.

## 1. Static Guardrails

Run from repository root:

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

Expected: exits 0 with no guardrail violations.

## 2. Pure Policy & Controller Unit Tests

Run targeted XCTest suite through `tools/xcode-verify`:

```sh
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination "platform=macOS,variant=Mac Catalyst" \
  -only-testing:SpitiTests/NavigationHoverPreviewTests
```

Expected: all tests pass, covering:
- `WorkspaceNavigationPolicy.hoverPreview(...)` for `.always` and `.modifiersOnly` targets across default and custom `NavigationModifierMap` chords.
- External URL `⌥` flip on `.note` (`Open in Browser` ↔ `Open in App`) and `.webPane` (`Open` ↔ `Open in Browser`).
- Kanban custom `defaultDisposition` override suppression on plain hover and reveal on modifier override.
- `NavigationHoverPreviewController` token-safe exit (`endHover(id:)`), `clear()`, and corner avoidance toggle.

## 3. Live Mac Catalyst Visual & Interactive Verification

1. Build and launch the Debug Mac Catalyst app against an isolated synthetic workspace (per `.agents/skills/verify-spiti/SKILL.md`).
2. Open a note containing an internal link and an external URL:
   - Hover the internal link → confirm Liquid Glass pill appears at bottom-leading: `Open · /path`.
   - Hold `⇧`, `⌘`, `⇧⌘`, `⌥⌘` without moving the mouse → confirm live updates to `Open in Split Right`, `Open in Background Tab`, `Open in New Tab`, `Open in New Window`.
   - Hover the external URL → confirm `Open in Browser · https://…`; hold `⌥` → confirm `Open in App · https://…`.
3. Hover sidebar rows, View rows, and breadcrumbs:
   - Confirm pill stays hidden on plain hover.
   - Hold `⇧` → confirm pill appears with `Open in Split Right · <target>`.
4. Move pointer over a link near the bottom-leading corner:
   - Confirm pill shifts to bottom-trailing without occluding the link.
5. Open a second detached window (`⌥⌘`-click a note) and hover a link in one window:
   - Confirm the pill appears only in the hovered window.
6. Capture light and dark appearance screenshots as user-facing proof.
