# Decision — Note image display

- **Slug** `note-image-display`
- **Decided** 2026-12-09
- **Verdict** go
- **Artifacts** [Intake](intake.md), [research](research.md), [problem](problem.md), [concept](concept.md)

| Criterion | Rating | Justification |
| --- | --- | --- |
| Problem validity | strong | Both behaviors are directly visible in the report. |
| Evidence strength | strong | Screenshots and the current implementation agree. |
| Value vs. inaction | adequate | Readers can inspect the whole attachment in place. |
| Feasibility / appetite | strong | Existing editor and photo viewer own both paths. |
| Strategic fit | strong | Restores Spec 010’s full-screen intent within the existing photo flow. |
| Risk posture | adequate | Responsive sizing and photo placement need a running review. |

## Rationale and Handoff

Proceed with a natural-proportion inline preview and a full-screen, initially fit-to-view photo. Keep zoom, Share, dismissal and local-file behavior. Verify both photo edges, adjacent text, and return to the note. Use the Instagram reference for presentation only. [Feature 017](../../../specs/017-note-image-display/spec.md)
