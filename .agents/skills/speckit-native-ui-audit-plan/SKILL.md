---
name: speckit-native-ui-audit-plan
description: Independently audit plan.md to ensure every planned iOS/macOS UI surface commits to real native SwiftUI or UIKit components rather than hand-rolled mimics.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: native-ui-audit:commands/speckit.native-ui-audit.plan.md
  version: 1.0.0
---

# Native UI Plan Audit (`after_plan` Hook)

You are running the mandatory `after_plan` native UI audit hook.

## Scope Check

1. Locate the active feature's `plan.md` and `spec.md` (via `.specify/scripts/bash/check-prerequisites.sh --json` or the active `specs/<feature>/` directory).
2. If `plan.md` does **not** touch iOS or Mac Catalyst UI (`apps/ios/`), emit:
   `Native UI Plan Audit: PASS (no iOS/macOS UI changes in plan)`
   and return immediately.

## Independent Audit (Never Grade Your Own Plan)

Spawn a **fresh, zero-context read-only subagent** (for example `research` or an isolated reviewer subagent). Pass it **only** the paths to `plan.md` and `spec.md` — do **not** pass your own rationale or conversation history — with this exact brief:

> You are a hostile Apple-platform UI architecture reviewer. Read ONLY `plan.md` and `spec.md`.
>
> For every UI control, container, or navigation chrome planned for `apps/ios/`:
> 1. Does `plan.md` explicitly name the real SwiftUI or UIKit platform class (`SwiftUI.List`, `UICollectionView` + `UICollectionLayoutListConfiguration` + `UICollectionViewListCell`, `UIToolbar`, `.toolbar`, `UISearchController`/`.searchable`, `Menu`, `.sheet`, `.inspector`, etc.)?
> 2. Does `plan.md` propose ANY hand-rolled mimic pretending to be a native component (for example: a `VStack`/`ForEach`/`Divider` pretending to be a list, custom press-highlight `ButtonStyle` pretending to be a cell, custom material/overlay chrome pretending to be a toolbar/sheet/nav bar/drawer, custom disclosure chevrons)?
> 3. For every new native UI surface, does `plan.md` include a **positive runtime UIKit hierarchy test** (mounting the view in `UIHostingController` and asserting the real UIKit class exists in the live view tree)?
>
> Return `VERDICT: PASS` with a table of `(Surface | Native Platform Class | Runtime Hierarchy Test)` or `VERDICT: FAIL` listing every violation and the exact real native class to use instead.

## Gate Resolution

- If the independent reviewer returns `VERDICT: PASS`, report the verdict table and continue.
- If it returns `VERDICT: FAIL`:
  - Revise `plan.md` to use the real native SwiftUI/UIKit component and add the runtime hierarchy test task.
  - If a genuine platform limitation prevents using the native component, **STOP and report the constraint to the user** — never silently approve a hand-rolled mimic.
  - Re-run the independent audit until it returns `VERDICT: PASS`.