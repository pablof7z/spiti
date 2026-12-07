# Problem Definition: Spiti+ iOS Onboarding & Settings Redesign

- **Slug**: ios-onboarding-and-settings
- **Created**: 2026-12-07
- **Inputs used**: intake.md | research.md

## Problem Statement

Household members opening Spiti+ on iOS without a linked group land on an empty workspace with no obvious path to create or join a household, and once linked, face a cluttered, prototype-grade Settings sheet that hides who is in the group, exposes a sync-breaking local folder picker, places destructive unlinking beside inviting, and buries identity editing at the bottom of the screen.

## Affected Users & Stakeholders

- **Users — First-time household members (iPhone/iPad)**: Open a fresh install and cannot immediately tell how to start a household or join via an invite without guessing to open Settings.
- **Users — Linked household members**: Cannot see who belongs to their group, cannot verify that someone they invited appears in the group, risk breaking sync by tapping `Notes folder` on iOS, and encounter a dated, confusing Settings layout compared to native iOS apps and Telegram.
- **Users — Mac Catalyst desktop users**: Rely on local folder selection on macOS (`Notes folder`) for Obsidian/filesystem interoperability and must not lose desktop capability when iOS Settings is cleaned up.
- **Stakeholders — Project owner (Pablo)**: Evaluates Spiti+ on TestFlight against native iOS and Telegram quality standards and decides product rules (including post-unlink offline behavior and membership depth).

## Goals

- Give unlinked users an immediate, dedicated, low-friction first impression focused solely on creating or joining a household group (no explanatory fluff or onboarding carousels).
- Bring Settings up to native iOS Settings and Telegram standards for visual hierarchy, iconography, grouping, and safe separation of destructive actions.
- Make personal identity (display name) clear, prominent, and consistent across Settings, member lists, and live collaboration.
- Make household membership transparent and navigable (`Settings > Group > Members`), placing member invitations naturally inside the membership experience rather than as a flat standalone row.
- Eliminate iOS-irrelevant and sync-breaking storage controls (`Notes folder`) on iOS while keeping desktop workflows intact where applicable.

## Non-Goals

- Adding multi-screen marketing walkthroughs, feature tours, or explanatory onboarding walls of text.
- Changing the underlying P2P transport (Iroh/Loro) or invite cryptographic protocol.
- Introducing profile photo uploads, custom usernames, phone numbers, or Telegram-style unrelated settings categories (notifications, sounds, chat folders, appearance themes).
- Redesigning the Home feed, Notes editor, Contacts CRM, or Search screens.

## Success Metrics

- **First-run clarity (qualitative / usability test)**: A new unlinked user on iOS can initiate creating or joining a group immediately from the launch screen in 1 tap without opening Settings (baseline: impossible from launch screen; requires discovering gear icon + Settings).
- **Settings UX & HIG conformance**: Post-change evaluation against the repository UX Heuristics and iOS HIG frameworks achieves ≥ 9/10 with 0 Severity 3+ issues across Light Mode, Dark Mode, and Accessibility XXXL text sizes (baseline: multiple Severity 3 issues in Settings visual hierarchy, discoverability, and error prevention).
- **Zero iOS folder-sync trap**: `Notes folder` is absent from iOS Settings, eliminating accidental switching out of group sync on iPhone/iPad (baseline: exposed prominently on every iOS device).
- **Member visibility**: Linked users can view every household member in their group and initiate a new invite within `Settings > Group > Members` (baseline: 0 members visible in Settings).
- **Identity consistency**: A user's edited display name matches across Settings, the group member list, and live collaboration (baseline: local display name diverges from `.household.json` after editing).
- **Zero accessibility regressions**: Automated accessibility audits pass with 0 unexempted failures on Onboarding, Settings, Group, Members, and Invite screens in Light/Standard and Dark/AXXXL.

## Cost of Inaction

Every new household member installed via TestFlight hits a confusing empty Home screen with no clear setup path, perceives the app as unfinished when opening Settings, risks breaking P2P sync via the exposed iOS `Notes folder` control, and has no way to see who belongs to their household group.

## Open Questions

- [NEEDS CLARIFICATION: Post-unlink offline access — Spec 008 currently preserves a private offline copy of notes after unlinking (`testCreateInviteUnlinkAndReopenNotes`). When a user unlinks a device that has notes, should the app return straight to onboarding (making Spiti+ strictly group-first), or offer a quiet path to view retained local notes offline?]
- [NEEDS CLARIFICATION: Member management depth — Should the first pass of `Settings > Group > Members` focus on viewing members + inviting new members, or also include removing members/devices and displaying headless folder peers (such as Kind2)?]
- [NEEDS CLARIFICATION: Mac Catalyst `Notes folder` — Confirm `Notes folder` should be removed on iOS only while remaining available on Mac, or removed on Mac too?]
