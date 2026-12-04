# Decision: Collaborative iOS Notes

- **Slug** `collaborative-ios-notes`
- **Decided** 2026-12-04
- **Verdict** go
- **Artifacts reviewed** [Intake](intake.md), [Research](research.md), [Problem](problem.md), [Concept](concept.md), [Household Apps Constitution](../../memory/constitution.md)

## Scorecard

| Criterion | Rating | Justification |
| --- | --- | --- |
| Problem validity | adequate | Pablo requested a specific workflow that two iOS devices can exercise. The frequency and impact of lost or overlapping edits in the household are unknown. [Users and demand](research.md#users--demand), [Success metrics](problem.md#success-metrics) |
| Evidence strength | adequate | The request establishes demand for a skeleton, and public documentation establishes plausible sync primitives and iOS constraints. End-to-end behavior and household use remain unverified. [Prior art](research.md#prior-art), [Data and constraints](research.md#data--constraints) |
| Value vs. inaction | unknown | Existing products cover parts of the workflow. The cost of the household's current workflow and the value of automatic merging in regular use are unmeasured. [Cost of inaction](problem.md#cost-of-inaction) |
| Feasibility / appetite fit | adequate | The two-device text trial bounds the first pass, and documented Swift sync libraries make it credible. The proposed budget and the chosen integration still need validation. [Option B](concept.md#option-b--merge-offline-text-edits) |
| Strategic fit | adequate | The pilot serves a single household workflow with observable checks. The specification still needs to define access, data ownership, and separate staging records. [Household Apps Constitution](../../memory/constitution.md), [Concept](concept.md#recommendation) |
| Risk posture | adequate | The concept bounds sync promises to an active app and calls for recoverable edits. Staging on two devices can exercise disconnects and retries. Access, overlap behavior, and reachability on kind2 still need to be resolved before household use. [Out of scope](concept.md#out-of-scope), [Assumptions to validate](concept.md#assumptions-to-validate) |

## Verdict & Rationale

**Go to specification for Option B.** The direct request and documented sync options justify specifying a small pilot that tests the defining behavior: two people can keep editing one shared note while offline and both see their work after reconnecting. The comparative value remains unknown until the household tries it. The specification should keep the scope small enough for a two-device trial to establish whether the workflow works and is worth using.

## Handoff to `$speckit-specify`

- **Problem** Household members need to keep working on the same note when their iOS devices lose connectivity and recover everyone's changes when they reconnect.
- **Chosen approach** Option B, merge offline edits to shared plain-text notes. Catch up when a connected app is active. Combine independent changes automatically and keep both contributions recoverable when changes overlap.
- **Pilot scope** A minimal notes client in `apps/ios` with a display name chosen per device and a fixed sync endpoint. The web service in `apps/backend` is intended to run continuously on kind2. Exercise one shared note on two authorized iOS devices using separate staging data before household use.
- **Out of scope** The first pass is limited to plain text, iOS, and foreground catch-up. Rich text, attachments, live cursors, revision browsing, broader household workflows, and fixed deadlines for background sync are outside that pilot.
- **Success criteria** Both devices can read and edit the shared note while disconnected. After reconnecting in sequence, they converge on a single note with both independent edits. Both contributions remain recoverable after overlapping edits. The devices can choose different display names independently. Describe observable outcomes for interrupted or repeated sync and unauthorized access.
- **Open questions** Choose the participating household members and trial note, and record their current workflow. Confirm minimum note actions, overlap presentation and deletion behavior, who can join, read and edit, and where names appear. Confirm foreground sync expectations, the kind2 endpoint and how devices reach it at home and away, recovery across app, device, and server restarts, supported iOS versions, and expected note volumes. [Problem questions](problem.md#open-questions), [Research gaps](research.md#gaps--open-questions)
