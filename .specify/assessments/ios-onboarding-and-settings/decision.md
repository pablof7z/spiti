# Decision: Spiti+ iOS Onboarding & Settings Redesign

- **Slug**: ios-onboarding-and-settings
- **Decided**: 2026-12-07
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Live TestFlight screenshots and source review confirm four concrete failures: dead-end unlinked first run, a sync-breaking iOS `Notes folder` picker, invisible group members, and prototype-grade Settings hierarchy with an adjacent destructive unlink action. |
| Evidence strength | strong | Every finding is grounded directly in live app screenshots, iOS SwiftUI views, Rust `notes-peer` membership/FFI code, Specs 004 & 008, and UI review tests. |
| Value vs. inaction | strong | Fixes first-run setup for every new household member, removes an active sync footgun on iOS, and brings Settings up to native iOS / Telegram quality. |
| Feasibility / appetite | strong | Option A fits a small appetite (3–5 days): focused SwiftUI redesign plus one narrow synced display-name update hook, avoiding complex revocation edge cases. |
| Strategic fit | strong | Directly fulfills `apps/ios/DESIGN.md`, Apple HIG, UX Heuristics, and the constitution's Clear App Ownership and Verification principles. |
| Risk posture | adequate | The main conflicts (Spec 008 post-unlink offline notes, Mac Catalyst local folder workflow, and unlinked UI review scenarios) are identified up front and bounded by clear product decisions before specification. |

## Verdict & Rationale

**Go** — proceed to `$speckit-specify` with **Option A (Dedicated Onboarding, Native Settings Overhaul & Synced Profile/Members)**. All six criteria score `strong` or `adequate`, evidence is grounded in the real codebase and live TestFlight build, and the cost of inaction directly hurts every new household member. Shipping Option A first solves the immediate onboarding and Settings quality problems within a small appetite—including fixing the hidden display-name divergence between local settings and the synced group roster—while leaving a clean extension path for member/device revocation and folder-peer visibility (Option B) in a subsequent slice.

## If go — Handoff to `$speckit-specify`

- **Problem**: Unlinked Spiti+ users land on an empty workspace with group setup hidden inside Settings, while linked users face a utilitarian Settings sheet that exposes a sync-breaking local folder picker on iOS, omits group member visibility, puts destructive unlinking beside inviting, and buries identity editing at the bottom.
- **Chosen approach**: **Option A** — Dedicated full-screen onboarding whenever no group is linked (Create a Group / Join a Group, zero fluff; remove `Create a Group` from Settings); native iOS Settings / Telegram-style Settings sheet led by a Profile identity card (colored monogram + display name whose edits sync to `.household.json`), a Group section with colored SF Symbol badges and member count drilling into `Group > Members` (member list + `(You)` badge + `Invite Member`) with `Unlink This iPhone` isolated at the bottom of Group; remove `Notes folder` on iOS (retain on Mac if confirmed).
- **In scope / out of scope**:
  - *In scope*: Dedicated unlinked onboarding (Create + Join via QR/link/incoming URL), redesigned Settings visual hierarchy, Profile edit syncing to the group roster, `Settings > Group > Members` list + Invite Member, safe isolation of Unlink, removing `Create a Group` from Settings, removing `Notes folder` on iOS, updating UI review tests and accessibility audits (Light/Dark + AXXXL).
  - *Out of scope*: In-app member/device revocation and headless folder-peer management (deferred to Option B follow-up), profile photo uploads, group renaming after creation, adding a 4th Settings tab, explanatory onboarding carousels.
- **Success metrics**: 1-tap Create/Join from launch when unlinked; ≥ 9/10 on UX Heuristics and iOS HIG with 0 Severity 3+ issues; zero `Notes folder` control on iOS; all synced group members visible in `Settings > Group > Members`; edited display names consistent across Profile, Members, and live cursors; 0 unexempted accessibility audit failures in Light/Standard and Dark/AXXXL.
- **Carried-forward open questions** *(resolved by project owner on 2026-12-07)*:
  - **Scope choice**: Confirmed **Option A** (Onboarding + native Settings overhaul + synced display-name edits + `Settings > Group > Members` list & invite; member/device revocation deferred).
  - **Post-unlink behavior**: Confirmed **unlinking returns directly to onboarding** (strictly group-first when unlinked; supersedes Spec 008's post-unlink solo offline workspace entry on iOS).
  - **Mac Catalyst `Notes folder`**: Confirmed **remove `Notes folder` on iOS only; keep it on Mac**.
