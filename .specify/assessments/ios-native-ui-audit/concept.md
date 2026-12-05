# Concept: Household Notes iOS Native UI/UX Audit and Remediation

- **Slug**: ios-native-ui-audit
- **Created**: 2026-12-05
- **Recommended option**: Option B — Native UI/UX Conformance and Expanded Simulator Review

## Options

### Option A — Minimal Critical Defect Patches
- **Sketch**: Fix only the Severity 3 accessibility and Dynamic Type defects found in the baseline audit: clamp live collaborator toolbar avatars and caret tags so they stay readable at AXXXL, restore an always-visible label and tappable style for Settings, make the Invite Welcome screen scrollable with feedback on invalid clipboard pastes, and distinguish blocked notes from pending notes. Leave Notes list empty/preview/search chrome, editor focus/keyboard dismissal, People menu color indicators, iPad split layout, and UI review test expansion unchanged.
- **Appetite**: small (1 day)
- **Trade-offs**: Fastest and lowest change surface, minimizing risk to the editor. However, it leaves multiple `apps/ios/DESIGN.md`, UX Heuristics, and iOS HIG gaps unaddressed (unprompted empty state, blank unfocused new-note canvas, uncolored dimmed People menu, no iPad adaptation, and no automated accessibility/visual coverage for live collaboration, invites, or error recovery), keeping UX/HIG scores around 7/10 rather than ≥9/10.
- **Rabbit holes**: Trying to tweak Settings contrast without testing both Light and Dark accessibility audits could re-introduce the earlier contrast warning.

### Option B — Native UI/UX Conformance and Expanded Simulator Review
- **Sketch**: Bring every existing Household Notes iOS screen into full conformance with `apps/ios/DESIGN.md`, UX Heuristics, iOS HIG, and the live editor contract using purely native iOS 17+ SwiftUI/UIKit patterns, without altering backend/sync protocols or adding new product features. Upgrade the Notes list (actionable empty state with New Note CTA, trimmed titles with 1-line body preview, local search filtering, distinct blocked/error status with retry, and adaptive iPad two-column navigation), Editor (auto-focus and subtle placeholder for newly created empty notes, visible Done action while editing, clear save-failure recovery banner preserving the draft, clamped collaborator avatars with `+N` overflow, color-keyed People menu, and Dynamic-Type-capped caret tags that remain visible at AXXXL), Settings (always-visible display-name label, distinct high-contrast Save button disabled when blank or unchanged, keyboard submit, and inline feedback that clears on re-edit), Invites (scrollable welcome screen, resilient invite-link paste with clear error feedback, device-agnostic copy, accessible QR code, and contextual share guidance), App startup (clean loading vs. retryable unavailable state), plus subtle native haptics and hardware keyboard shortcuts. Expand `HouseholdNotesUIReview` with synthetic review flags to exercise and accessibility-audit live collaboration, invites, error recovery, and iPad layout on disposable simulators.
- **Appetite**: small (2–3 days)
- **Trade-offs**: Achieves ≥9/10 on both UX Heuristics and iOS HIG Design while keeping the app minimal and strictly iOS-only. Requires careful verification of `CollaborativeNoteEditor` focus/selection behavior and UI review tests so live collaboration and offline durability invariants remain untouched.
- **Rabbit holes**: Over-customizing SwiftUI `Menu` or `UITextView` internals instead of sticking to standard iOS 17 APIs; accidentally coupling review launch flags to staging/production code paths; or breaking existing XCUITest selectors while improving labels/hierarchy.

### Option C — Full Design System, Branding, and External Tooling Pipeline
- **Sketch**: Execute Option B plus design a bespoke app icon and visual identity kit, introduce a tokenized `DesignTokens.swift` layer, configure external Apple Docs MCP and Figma Remote MCP integrations, and create custom wrappers around SwiftUI controls.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**: Adds polish and long-term design-system scaffolding, but introduces external dependencies, requires owner aesthetic decisions for branding, and directly conflicts with the pilot's simplicity constraint (Constitution III) and non-goals.
- **Rabbit holes**: Design-token bikeshedding, external MCP auth/maintenance overhead, and custom components that lose built-in Apple accessibility behavior.

## Recommendation

**Recommend Option B — Native UI/UX Conformance and Expanded Simulator Review.** It directly resolves every Severity 3 and Severity 2 finding evidenced in `research.md`, raises both UX Heuristics and iOS HIG Design scores from 4–5/10 to ≥9/10, fulfills `apps/ios/DESIGN.md` and `specs/003-live-note-collaboration/contracts/editor.md`, and closes the simulator review coverage gaps (including iPad and live collaboration accessibility audits) within a small, self-contained iOS-only appetite.

## Out of Scope (for the recommended option)

- New product capabilities beyond existing pilot specs: note deletion, folders/tags, Markdown or rich-text formatting, attachments, public sharing, or push notifications.
- Any changes to `apps/backend/`, `SyncContract`, `LiveNoteProtocol`, or `NotesInvite` wire/payload formats.
- Bespoke visual branding or custom AppIcon artwork (deferred to a dedicated owner-directed visual pass).
- External tooling setup (Apple Docs MCP, Figma Remote MCP, or DigDig OpenAI OAuth re-authentication).
- Modifying or overwriting the staging installation on the paired `Household Notes UI Review` simulator.

## Assumptions to Validate

- Local in-memory `.searchable` filtering on the Notes list fits the pilot's minimal UX without cluttering empty or small lists (e.g., hidden or unobtrusive when scrolled/empty).
- Auto-focusing a newly created empty note works reliably with `CollaborativeNoteEditor`'s `UITextView` composition lock and does not disrupt `testWriteAndReopenNote` or `testLiveSelectionWithNativeKeyboard`.
- Adaptive `NavigationSplitView` on regular-width iPad preserves identical single-column `NavigationStack` behavior on compact iPhone screens without breaking navigation state or UI review assertions.
- Synthetic `DEBUG && targetEnvironment(simulator)` review launch flags can exercise Invite Welcome, Share Invite, and Save Failure states in `HouseholdNotesUIReview` without leaking into `Staging` or `Release` builds.
