# Concept: Spiti+ iOS Onboarding & Settings Redesign

- **Slug**: ios-onboarding-and-settings
- **Created**: 2026-12-07
- **Recommended option**: Option A — Dedicated Onboarding, Native Settings Overhaul & Synced Profile/Members

## Options

### Option A — Dedicated Onboarding, Native Settings Overhaul & Synced Profile/Members
- **Sketch**: Whenever no group is linked on launch, Spiti+ presents a dedicated, uncluttered full-screen onboarding view centered on two clear actions — **Create a Group** and **Join a Group** (supporting QR scan, link paste, and incoming invite URLs) — with zero marketing slides or walls of text. (If a device was unlinked while holding local notes, a subtle secondary path or explicit product decision governs whether private notes remain reachable; `Create a Group` is removed from Settings either way.) Once linked, Settings is redesigned along native iOS Settings and Telegram conventions: a prominent top **Profile** card (colored initials monogram + display name + subtitle, tapping into an Edit Profile view whose save updates both the local display name and the synced group roster so names never diverge), followed by a clean **Group** section/card with colored rounded-square SF Symbol badges and trailing member count drilling into `Group` (`Members` + isolated `Unlink This iPhone` at the bottom). Inside `Group > Members`, the user sees everyone in the household (with initials avatars and a `(You)` badge) plus a clear **Invite Member** action right where membership lives. `Notes folder` is removed from Settings on iOS (retained only on Mac Catalyst if still needed for local Obsidian folders).
- **Appetite**: small (3–5 days)
- **Trade-offs**:
  - *Wins*: Solves every usability and visual-quality gap Pablo called out; ships quickly for TestFlight; aligns with Apple HIG and Telegram's clean hierarchy; fixes the latent bug where editing your display name silently diverges from the synced household roster; keeps Rust/protocol changes tiny (one single synced display-name update hook).
  - *Sacrifices*: `Members` starts as view + invite only — revoking/removing members or inspecting headless folder peers (like Kind2) stays deferred to a follow-up slice.
- **Rabbit holes**:
  - Getting pulled into custom profile photo uploads or asset syncing for avatars (keep deterministic colored monograms matching existing `CollaboratorColor`).
  - Reworking group-rename rules in Rust (group equality currently compares both `id` and `name`, so renaming a group would break live peer auth unless refactored — keep group name immutable for now).
  - Accidentally breaking existing UI review tests (`sample-workspace`, `sidebar-showcase`, `save-failure`) that currently boot unlinked, or silently regressing Spec 008's post-unlink offline notes test without an explicit decision.

### Option B — Full Onboarding, Native Settings & Complete Member/Device Lifecycle
- **Sketch**: Everything in Option A (dedicated unlinked onboarding, native iOS/Telegram-grade Settings visual hierarchy, Profile identity card with synced display name, `Settings > Group > Members`, removal of `Create a Group` and iOS `Notes folder`), plus full membership management inside `Group > Members`: displaying per-member linked devices and headless folder peers (such as Kind2), and allowing household members to remove a member or revoke a device directly from the Members screen with confirmation safeguards (preventing accidental self-removal or leaving a group orphaned).
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**:
  - *Wins*: Delivers a truly complete membership console on day one — users can see Kind2/desktop peers alongside people and revoke lost devices or departing members in-app without editing `.household.json` by hand.
  - *Sacrifices*: Roughly doubles scope and verification complexity by adding multi-peer revocation edge cases, Rust FFI schema expansion (exposing peer-to-person mappings and mutation APIs), XCFramework rebuild/testing overhead, and real-device multi-peer revocation trials before the urgent Settings/Onboarding polish reaches TestFlight.
- **Rabbit holes**:
  - Revocation edge cases (concurrent offline re-invites, last-member removal, revoking a peer that has unsynced edits, distinguishing "invited, not yet joined" from "active peer" when `.household.json` doesn't track join timestamps today).
  - Designing a full device-management UI (like Telegram's `Devices` screen) when most households only have 2–4 phones plus Kind2.

## Recommendation

**Option A — Dedicated Onboarding, Native Settings Overhaul & Synced Profile/Members.**

Option A directly hits every goal and success metric in `problem.md` within a `small` appetite: new unlinked users immediately get a crisp Create-or-Join onboarding screen, iOS users lose the sync-breaking `Notes folder` trap and awkward `Create a Group` settings row, Settings rises to native iOS/Telegram visual polish, and `Settings > Group > Members` gives clear visibility into who belongs to the group (with synced display-name edits so Profile and Members never contradict each other). Member/device revocation and folder-peer visibility (Option B's extra scope) layer cleanly onto the exact same `Settings > Group > Members` screen in a later spec without reworking the UI.

## Out of Scope (for the recommended option)

- In-app member removal / device revocation and displaying per-device / headless folder-peer lists (deferred; Option B follow-up).
- Profile photo uploads or avatar image storage in `.household.json` (use colored monogram avatars).
- Renaming an existing group after creation (blocked by current `Group` equality checks in Rust sync).
- Moving Settings into a 4th bottom tab (keep Settings reachable from the existing toolbar button and `⌘,`, while giving the Settings screen itself a native iOS/Telegram layout).
- Multi-screen onboarding tutorials, illustrations, or explanatory slides.

## Assumptions to Validate

- Pablo agrees on post-unlink behavior: whether unlinking returns the user straight to onboarding (dropping solo offline mode on iOS) or retains a quiet offline-copy escape hatch when local notes exist (Spec 008 tension).
- Pablo confirms `Notes folder` is removed on iOS only while staying available on Mac Catalyst (`isRunningOnMac`) for local folder / Obsidian workflows.
- Colored initials monograms are sufficient for the Profile header and Members rows without custom profile photos.
- Viewing members + inviting inside `Settings > Group > Members` is the right first milestone (Option A) rather than blocking launch on in-app member/device revocation (Option B).
