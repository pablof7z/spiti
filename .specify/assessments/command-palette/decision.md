# Decision: Command Palette

- **Slug**: command-palette
- **Decided**: 2026-12-15
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct daily-driver request from Pablo; copying note paths and invoking commands via `⌘P` is foundational for a keyboard-first notes app. |
| Evidence strength | strong | Codebase verified: `⌘P` is unbound globally, `QuickOpenView`/`QuickOpenFuzzyMatcher`/`HotkeysStore`/`MacWorkspaceCommandRouter` provide exact reusable building blocks. |
| Value vs. inaction | strong | Immediately unlocks missing clipboard actions (relative path, mirror path, wikilink, deep link) and makes all workspace/pane/group actions discoverable. |
| Feasibility / appetite | strong | Small appetite; pure SwiftUI + existing UIKit key-command field, zero Rust/CRDT risk. |
| Strategic fit | strong | Aligns with Constitution Principle III (simplest design, clear app ownership) and native iOS 26 / Mac Catalyst HIG. |
| Risk posture | strong | Low risk; isolated modal sheet, zero impact on typing hot paths or sync storage. |

## Verdict & Rationale

**Go.** High user value, clear scope, and strong architectural fit with existing Spiti+ patterns (`QuickOpenView`, `HotkeysStore`, `SpitiCommands`). Proceed directly to `$speckit-specify`.

## If go — Handoff to `$speckit-specify`

- **Problem**: Users lack a fast, keyboard-first Command Palette (`⌘P`) to search and invoke contextual workspace and note actions (including copying the current file path).
- **Chosen approach**: Option A — Dedicated Native Command Palette Sheet (`⌘P`) integrated with `HotkeysStore`, `SpitiCommands`, `MacWorkspaceCommandRouter`, and iOS menus.
- **In scope / out of scope**: Contextual note/clipboard/navigation/view/group/Mac-pane commands, fuzzy matching, shortcut badges, recent-command ordering, clipboard toast feedback. Out of scope: file search (`⌘O`), user-defined scripts, multi-step prompts.
- **Success metrics**: `⌘P` opens and executes commands in 3–5 keystrokes; clipboard actions copy exact values; all guardrails and unit/UI tests pass.
- **Carried-forward open questions**: None blocking.
