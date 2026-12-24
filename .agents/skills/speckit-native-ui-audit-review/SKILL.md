---
name: speckit-native-ui-audit-review
description: Independently audit the raw iOS Swift diff with a zero-context hostile reviewer to catch any hand-rolled mimic of a native SwiftUI/UIKit component and verify runtime hierarchy tests.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: native-ui-audit:commands/speckit.native-ui-audit.review.md
  version: 1.0.0
---

# Native UI Implementation Audit (`after_implement` / `after_converge` Hook)

You are running the mandatory `after_implement` / `after_converge` native UI audit hook.

## Scope Check

1. Collect the Swift UI diff for this feature:
   ```sh
   git diff origin/master...HEAD -- apps/ios/Spiti/ apps/ios/SpitiTests/ apps/ios/SpitiUIReviewTests/
   git diff -- apps/ios/Spiti/ apps/ios/SpitiTests/ apps/ios/SpitiUIReviewTests/
   ```
   (Include any newly added untracked `.swift` files under `apps/ios/Spiti/`, `apps/ios/SpitiTests/`, or `apps/ios/SpitiUIReviewTests/`.)
2. If no files under `apps/ios/Spiti/` were added or modified, emit:
   `Native UI Implementation Audit: PASS (no iOS/macOS UI changes)`
   and return immediately.

## Independent Hostile Diff Audit (Never Grade Your Own Homework)

Spawn a **fresh, zero-context read-only subagent** (never the implementing agent evaluating its own work). Give it **ONLY** the raw diff / changed Swift file paths — **never** your explanations, excuses, or commit messages — with this exact brief:

> You are a hostile iOS / Mac Catalyst code reviewer. Inspect ONLY the Swift diff under `apps/ios/Spiti/`, `apps/ios/SpitiTests/`, and `apps/ios/SpitiUIReviewTests/`. Ignore business logic.
>
> Answer two questions strictly from the code:
> 1. **No hand-rolled mimics:** Does this diff hand-roll ANY UI control, list, row, separator, disclosure indicator, selection/press highlight, toolbar, search bar, sheet, popover, or navigation chrome that Apple's SwiftUI or UIKit already provides natively? (e.g., `VStack`+`ForEach`+`Button`+`Divider` instead of `List` or `UICollectionView`+`UICollectionLayoutListConfiguration`+`UICollectionViewListCell`; custom `ButtonStyle` faking cell selection; custom chrome faking `.toolbar`/`Menu`/`UISearchController`/`.sheet`).
> 2. **Positive runtime proof:** Mount each new native surface and assert its public UIKit class in `SpitiTests` wherever the platform exposes one. SwiftUI can expose an individual control through accessibility without a separate public UIKit object. In that case, keep the mounted hierarchy assertion for its containing surface when available and require a `SpitiUIReviewTests` case that locates the named control through its accessibility identifier or role and checks its behavior. Apply this on the affected platforms. Screenshots and data-model tests alone do not prove the control.
>
> Return:
> - `VERDICT: PASS` with a table of `(File:Line | UI Surface | Native Component | Runtime Evidence)`, OR
> - `VERDICT: FAIL` listing every violation with `file:line`, what was hand-rolled or unproven, and the exact native SwiftUI/UIKit class or hierarchy test required.

## Gate Resolution

- **On `VERDICT: PASS`:** Output the reviewer's verdict table in your completion report and proceed.
- **On `VERDICT: FAIL`:**
  1. Do **NOT** rationalize the mimic or claim it is "native-style".
  2. Replace every hand-rolled mimic with the real SwiftUI or UIKit native component and add the mounted hierarchy and named interaction coverage required above.
  3. If a real platform constraint genuinely blocks the native component, **STOP and report the constraint to the user** before shipping anything.
  4. Re-run `tools/xcode-verify test` and re-run this independent diff audit until it returns `VERDICT: PASS`.
