# Problem Definition: Household Notes iOS Native UI/UX Audit and Remediation

- **Slug**: ios-native-ui-audit
- **Created**: 2026-12-05
- **Inputs used**: `intake.md`, `research.md`

## Problem Statement

Household members using Household Notes on iOS encounter broken layouts at accessibility text sizes, unlabeled or indistinguishable settings controls, silent failures when pasting invites or encountering blocked/failed saves, and unprompted empty screens across the app's primary flows. Because the repository's native UI guidelines (`apps/ios/DESIGN.md`), UX Heuristics, iOS HIG Design skills, and automated simulator review were introduced after the initial screens and live collaboration views were built, the app currently scores 4/10 on UX Heuristics and 5/10 on iOS HIG Design, with major gaps in both user experience and automated review coverage.

## Affected Users & Stakeholders

- **Users**: Household members (e.g., Pablo and Marina) reading, creating, editing, and co-editing shared plain-text notes on iPhone and iPad, including users relying on Dark Mode, large Dynamic Type sizes, VoiceOver, or link-based invite onboarding.
- **Stakeholders**: Project owner (Pablo), who wants Household Notes to meet Apple's native UX/UI standards and maintain reliable, repeatable simulator verification without adding unnecessary complexity or breaking live collaboration.

## Goals

- Eliminate all Severity 3+ (Major/Catastrophic) usability, accessibility, and Dynamic Type defects across Notes list, Note editor (including live collaboration), Settings, Invite onboarding/sharing, and error/offline states.
- Make every primary action, input label, sync/error state, and collaborator identity immediately recognizable without guessing or silent failure.
- Bring Household Notes into conformance with `apps/ios/DESIGN.md`, Apple HIG, WCAG 2.1 AA, and `specs/003-live-note-collaboration/contracts/editor.md` on both compact iPhone and regular-width iPad screens, in Light and Dark appearances, and at both standard and largest accessibility text sizes.
- Expand repeatable simulator UI review coverage so critical flows (including live collaboration accessibility, invite onboarding/sharing, and error recovery) are continuously verified with visual screenshots and automated accessibility audits.

## Non-Goals

- Adding new product capabilities outside the existing pilot specs (no note deletion, rich text/Markdown formatting, folders/tags, attachments, public sharing, or backend/protocol changes).
- Introducing external design tooling pipelines (Apple Docs MCP servers, Figma Remote MCP, or external token generators).
- Replacing the underlying offline storage, sync state machine, or WebSocket live collaboration protocol.
- Touching or overwriting the Release build installed on the paired `Household Notes UI Review` simulator.

## Success Metrics

- **UX Heuristics score**: Raise from **4/10** baseline to **≥9/10** with zero Severity 3+ issues and ≤1 failed Quick Diagnostic row (qualitative heuristic evaluation grounded in `.agents/skills/ux-heuristics/SKILL.md`).
- **iOS HIG Design score**: Raise from **5/10** baseline to **≥9/10** across all 6 Quick Diagnostic checks and native idiom criteria (grounded in `.agents/skills/ios-hig-design/SKILL.md`).
- **Accessibility & Dynamic Type pass rate**: **0** unexempted `XCUIApplication.performAccessibilityAudit()` failures across Notes list, Editor (solo and live collaboration), Settings, Invite Welcome, Share Invite, and error/retry review flows in both Light/Standard and Dark/Accessibility-XXXL modes (baseline: only 4 solo screens audited; live collaboration, invites, and error states unaudited; Settings Done button exempted).
- **Visual inspection pass rate**: **0** clipped, overflowing, hidden, or unreadable elements in exported simulator screenshots on compact iPhone SE (3rd gen) and iPad (baseline: clipped toolbar avatars and vanished Marina name tag in Dark AXXXL; unlabeled Settings field and flat button; unprompted empty states).
- **Regression stability**: **100%** of existing iOS unit tests (18/18) and UI review tests pass without weakening live collaboration or offline durability invariants.

## Cost of Inaction

Household members continue hitting silent invite-paste failures, confusing Settings controls, misleading `"Waiting to sync"` labels on blocked notes, blank unprompted note editors, and broken live-collaboration overlays at larger text sizes. Meanwhile, future features (such as Markdown editing) will copy or layer onto non-conforming UI patterns, making remediation progressively more expensive.

## Open Questions

- [NEEDS CLARIFICATION: Should local in-list note search be included in this remediation pass, or deferred to keep the Notes list strictly minimal?]
- [NEEDS CLARIFICATION: Should a simple native app icon asset be included now or deferred to a separate visual identity pass?]
- [NEEDS CLARIFICATION: Should iPad layout adapt to two-column split navigation now, or remain single-column with verified iPad simulator review?]
