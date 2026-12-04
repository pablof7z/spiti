# Concept: Collaborative iOS Notes

- **Slug** `collaborative-ios-notes`
- **Created** 2026-12-04
- **Recommended option** B. Merge offline text edits

## Options

### Option A — Sync whole notes and preserve conflicting drafts

- **Sketch** — Each household member can edit a shared note offline. When devices reconnect, an edit to a note that has also changed elsewhere is preserved as a recoverable draft. The user reconciles the two versions.
- **Appetite** — Small (days) as a provisional budget for a narrow trial.
- **Trade-offs** — Edits are recoverable with simpler sync behavior. Users must reconcile two versions even when they edited different parts of the note, so the two-device catch-up criterion would require a manual step. [Prior art](research.md#prior-art), [Success metrics](problem.md#success-metrics)
- **Rabbit holes** — Comparing full drafts, combining repeated conflicts, and keeping superseded drafts discoverable can turn a minimal editor into a version browser.

### Option B — Merge offline text edits

- **Sketch** — Household members choose a display name on each device and edit shared plain-text notes online or offline. Devices can catch up through the always-on service on kind2 when they reconnect at different times. Separate changes appear together when sync completes. When edits overlap, both contributions remain recoverable.
- **Appetite** — Medium (weeks) as a provisional budget ceiling for the skeleton and a two-device trial. The research establishes potential building blocks. The actual work for iOS integration and edit recovery remains uncertain. [Prior art](research.md#prior-art), [Data and constraints](research.md#data--constraints)
- **Trade-offs** — The common case of edits to different parts of a note requires no manual reconciliation. The overlap case still needs a clear user experience. Preserving work through a disconnect and an app or server restart adds more to verify than the size of the editor suggests. [Success metrics](problem.md#success-metrics), [Evidence against](research.md#evidence-against-the-idea)
- **Rabbit holes** — Rich-text merging, live cursors, detailed revision history, and expectations of immediate catch-up while iOS has suspended the app. [Data and constraints](research.md#data--constraints)

### Option C — Trial an existing notes app

- **Sketch** — Use one real household note on two iOS devices in an existing offline-capable notes app. Try the household workflow with edits made during a disconnect and compare what each user sees after reconnecting.
- **Appetite** — Small (days) for a trial. Self-hosting an existing product could require separate setup.
- **Trade-offs** — Existing tools let the household try the workflow sooner. The result depends on the product's identity, hosting, and conflict behavior. The research has yet to confirm any existing option that covers all requested behaviors, including a display name chosen per device. [Market context](research.md#market--context)
- **Rabbit holes** — Working around another product's conflict behavior or maintaining a broader self-hosted stack for a small household trial. [Market context](research.md#market--context)

## Recommendation

Choose **Option B**. Start with a two-device trial on one shared plain-text note. Both users should be able to edit it offline, reconnect in sequence, and see both independent changes in a single note. If their edits overlap, each contribution should remain recoverable. This exercises the collaboration behavior that motivated the skeleton and gives a concrete test for whether the approach earns its complexity. [Success metrics](problem.md#success-metrics)

## Out of Scope

- Detailed household workflows and clients for platforms beyond iOS.
- Rich text, attachments, live cursors, and revision browsing. The first pass covers plain-text notes and recovery of overlapping edits.
- A fixed sync deadline while the app is suspended. The initial proposed target is catch-up when a connected app is active again. [iOS background sync timing](research.md#data--constraints)

## Assumptions to Validate

- Combining independent edits automatically is worth the extra work for a real household note. The frequency and impact of conflicting edits are unknown.
- The first trial can demonstrate the workflow with two authorized devices and one shared note. Who can read or edit and where display names appear remain open.
- Plain text is enough for the first workflow. Confirm the minimum note actions and the expected outcome when overlapping edits or a deletion reach another device.
- Catch-up while a connected app is active satisfies the initial timing requirement. Confirm how devices reach kind2 from home and away, and which work must survive restart.
- Supported iOS versions and expected note volumes fit the trial. Cross-device behavior on the intended versions remains unverified. [Open questions](problem.md#open-questions), [Research gaps](research.md#gaps--open-questions)
