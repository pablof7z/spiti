# Decision: Household Notes iOS Native UI/UX Audit and Remediation

- **Slug**: ios-native-ui-audit
- **Decided**: 2026-12-05
- **Verdict**: go
- **Artifacts reviewed**: `intake.md`, `research.md`, `problem.md`, `concept.md`, `.specify/memory/constitution.md`

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct code inspection and simulator screenshots at commit `fae02b4` confirm Severity 3 accessibility, Dynamic Type, labeling, and error-recovery defects across core household flows (`problem.md`, `research.md`). |
| Evidence strength | strong | Every finding is verified against current Swift source files, 22 exported screenshots on iPhone SE (iOS 26.5, Light/Standard and Dark/AXXXL), 18 passing unit tests, and the project's governing specs and UX/HIG skills (`research.md`). |
| Value vs. inaction | strong | Eliminates immediate daily friction (silent invite-paste drops, unlabeled Settings, clipped/vanished live-collaboration UI at large text) and prevents future features from inheriting non-conforming patterns (`problem.md`). |
| Feasibility / appetite | strong | Option B uses purely native iOS 17+ SwiftUI/UIKit APIs strictly within `apps/ios/`, requires zero backend or wire-protocol changes, and fits a small (2–3 day) appetite (`concept.md`). |
| Strategic fit | strong | Directly fulfills `AGENTS.md`, `apps/ios/DESIGN.md`, `specs/003-live-note-collaboration/contracts/editor.md`, and Household Apps Constitution Principles III (Clear App Ownership / simplest design) and V (Verification on Real Workflows). |
| Risk posture | adequate | Key risks—disrupting `CollaborativeNoteEditor` marked-text/selection handling or leaking review flags into Release builds—are well understood and mitigated via strict `DEBUG && targetEnvironment(simulator)` gating, unit tests, and multi-configuration simulator audits (`concept.md`, `research.md`). |

## Verdict & Rationale

**Go to `$speckit-specify` for Option B (Native UI/UX Conformance and Expanded Simulator Review).** Every scorecard criterion is rated `strong` or `adequate`, with high-confidence direct evidence from the live iOS app and zero unresolved blocking ambiguities. Proceeding directly to specification enables disciplined, testable remediation of all Severity 2–3 native UI/UX defects and closes the simulator accessibility and iPad review coverage gaps while keeping scope tightly bounded to `apps/ios/`.

## If go — Handoff to `$speckit-specify`

- **Problem**: Household Notes on iOS currently scores 4/10 on UX Heuristics and 5/10 on iOS HIG Design due to broken Dynamic Type rendering in live collaboration, unlabeled/flat Settings controls, silent invite-paste and error states, unprompted empty screens, missing iPad adaptation, and incomplete simulator accessibility/visual review coverage.
- **Chosen approach**: Option B — Native UI/UX Conformance and Expanded Simulator Review strictly inside `apps/ios/` using standard iOS 17+ patterns.
- **In scope / out of scope**:
  - *In scope*: Notes list (actionable empty state, trimmed titles + body preview, local search filtering, distinct blocked/error states with retry, adaptive iPad split layout); Note editor (auto-focus + placeholder for new empty notes, keyboard Done button, clear save-failure recovery banner, clamped live avatars with `+N` overflow, color-coded People menu, Dynamic-Type-capped readable caret tags); Settings (always-visible display-name label, distinct high-contrast Save button disabled when blank or unchanged, keyboard submit, self-clearing save confirmation); Invites (scrollable welcome screen, resilient invite-link paste with clear error feedback, device-agnostic copy, VoiceOver-accessible QR code, contextual share guidance); App startup (clean loading vs. retryable unavailable state); subtle native haptics and hardware keyboard shortcuts; expanded synthetic `HouseholdNotesUIReview` accessibility and visual verification on compact iPhone and iPad in Light/Standard and Dark/AXXXL.
  - *Out of scope*: New product features (deletion, rich text/Markdown, folders/tags, attachments, public sharing), backend or wire-protocol changes, custom AppIcon/branding artwork, external MCP/Figma pipelines, and modifying the paired `Household Notes UI Review` simulator.
- **Success metrics**: UX Heuristics ≥9/10 (0 Severity 3+ issues), iOS HIG Design ≥9/10, 0 unexempted `performAccessibilityAudit()` failures across all audited screens in Light/Standard and Dark/AXXXL, 0 clipped/hidden/unreadable visual defects on iPhone SE and iPad screenshots, and 100% passing iOS unit + UI review tests.
- **Carried-forward open questions**: Resolved as reasonable autonomous defaults to validate in spec/plan: (1) include native local `.searchable` filtering on Notes list when notes exist; (2) defer custom AppIcon artwork to a separate branding pass; (3) adopt adaptive `NavigationSplitView` on regular-width iPad while preserving compact `NavigationStack` behavior on iPhone; (4) gate additional UI review fixtures strictly behind `DEBUG && targetEnvironment(simulator)` launch flags.
