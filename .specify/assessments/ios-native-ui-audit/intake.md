# Idea Intake: Household Notes iOS Native UI/UX Audit and Remediation

- **Slug**: ios-native-ui-audit
- **Created**: 2026-12-05
- **Source**: pasted text + repo paths (`AGENTS.md`, `apps/ios/DESIGN.md`, `.agents/skills/ux-heuristics/SKILL.md`, `.agents/skills/ios-hig-design/SKILL.md`, `apps/ios/`) + prior session `01a241b7-4460-7ce2-8f74-f25f55bdad8d`
- **Type**: improvement

## Idea (as captured)

> "/prime-context run digdig read 01a241b7-4460-7ce2-8f74-f25f55bdad8d/transcript"
> "/speckit-assess-intake I want you to perform an audit and plan based on those guidelines"
> "/goal sure, and drive in autonomous mode through all the needed speckit commands including all required speckit-assess-* commands, plan, task and implementation"

Context from session `01a241b7-4460-7ce2-8f74-f25f55bdad8d` (cross-checked against commits `ccdf5bf` and `8ccb34b` and the repository): the repository now defines native iOS UI guidelines in `AGENTS.md` and `apps/ios/DESIGN.md`, a simulator UI review test harness (`HouseholdNotesUIReview`), and vendored Wondelai UX Heuristics (`1.6.0`) and iOS HIG Design (`1.5.1`) skills under `.agents/skills/`.

## Restated

Audit the current Household Notes iOS app (`apps/ios/`) against the repository's native UI guidelines (`AGENTS.md`, `apps/ios/DESIGN.md`), UX Heuristics, iOS Human Interface Guidelines, and simulator-based visual and accessibility checks, then plan and implement targeted improvements to bring the app's screens, flows, and review coverage into alignment with those guidelines.

## Origin & Context

- **Raised by**: Project owner (Pablo), immediately after priming context from session `01a241b7-4460-7ce2-8f74-f25f55bdad8d` ("Review generated agent guidance")
- **Trigger**: After establishing the native iOS UI review workflow and vendoring the UX Heuristics and iOS HIG Design skills, the app itself—including newly added live collaboration UI (avatars, collaborator highlights, live cursors, invite/sharing flows, editor, list, and settings)—has not undergone a full end-to-end heuristic, HIG, and simulator/accessibility audit and remediation pass.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Which concrete UX heuristic violations, Apple HIG gaps, accessibility failures, Dynamic Type issues, Dark Mode contrast problems, or layout defects currently exist across every Household Notes iOS screen (Notes list, Editor, Live Collaboration UI, Settings, Invites, Error/Offline/Empty states)?]
- [NEEDS CLARIFICATION: Does the current `HouseholdNotesUIReview` harness cover all critical screens, states (empty, error, offline, invites, live collaboration, iPad layout), and appearances, or do gaps exist in the review coverage itself?]
- [NEEDS CLARIFICATION: Which findings belong in an immediate, focused remediation scope versus out-of-scope product changes (such as new features outside `specs/002-collaborative-ios-notes/spec.md` or external MCP/Figma tooling)?]
- [NEEDS CLARIFICATION: Are any files in `apps/ios/HouseholdNotes/` currently under active concurrent modification by `@range-219-codex` (live collaboration work on `master`) that affect coordination or branch sequencing?]
