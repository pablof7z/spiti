# Problem Definition: Collaborative iOS Notes

- **Slug** `collaborative-ios-notes`
- **Created** 2026-12-04
- **Inputs used** [Intake](intake.md) and [Research](research.md)

## Problem Statement

Household members need to keep working on the same note from different iOS devices when one or more devices lose connectivity. When they reconnect, each person needs to see the shared changes and recover their work if edits overlap.

## Affected Users & Stakeholders

- **Users** Household members who want to share and edit notes from separate iOS devices. The first participants and the household note they will share are open. [Research on users and demand](research.md#users--demand)
- **Stakeholder** Pablo requested the initial workflow and identified kind2 as the host. He plans to provide detailed product behavior later. [Intake](intake.md#origin--context)

## Goals

- Keep a previously available shared note readable and editable without a connection.
- Preserve each person's edits and let devices catch up after reconnecting, even when collaborators reconnect at different times.
- Let each device choose the user's display name.
- Keep the first pass focused on simple note taking and cross-device collaboration. [Intake](intake.md#restated)

## Non-Goals

- A full notes product or detailed household workflows. Pablo will define the broader product behavior after the skeleton. [Intake](intake.md#origin--context)
- Client apps for platforms beyond iOS in this first pass. [Intake](intake.md#restated)

## Success Metrics

Current household baselines are unknown. These pass criteria translate the requested workflow into observable outcomes. Timing and the presentation of conflicting edits are open. [Intake](intake.md#first-glance-unknowns), [Research gaps](research.md#gaps--open-questions)

| Scenario | Pass criterion |
| --- | --- |
| Work offline | A participant can read and edit a previously available shared note while disconnected. Their edits remain available locally before reconnecting. |
| Catch up across two devices | Both devices make different, non-overlapping edits while disconnected. After they reconnect in sequence, both display the same note containing both edits. |
| Preserve overlapping work | When two offline edits affect the same text, both contributions remain recoverable after the devices catch up. |
| Choose a display name | Two devices can each choose a different display name independently. |

## Cost of Inaction

Without this project, the household would have to meet the need with an existing tool or its current workflow. Existing products cover offline notes and sync. The household's current workflow, frequency of overlapping edits, and cost of any workarounds are unmeasured, so the cost of doing nothing is unknown. [Market context](research.md#market--context), [Evidence against](research.md#evidence-against-the-idea)

## Open Questions

- [NEEDS CLARIFICATION: Which household members and shared note should the first trial use, what do they use today, and how often do offline edits overlap?]
- [NEEDS CLARIFICATION: Which note actions belong in the skeleton, and what should users see when edits overlap or one person deletes a note being edited elsewhere?]
- [NEEDS CLARIFICATION: Who can join, read, and edit, and where should a device's chosen display name appear?]
- [NEEDS CLARIFICATION: Is catch-up when the app is opened or returns to the foreground sufficient, and what delay is acceptable while it stays in the background?]
- [NEEDS CLARIFICATION: How should devices reach kind2 at home and away, and what work must remain recoverable after an app, device, or server restart?]
- [NEEDS CLARIFICATION: What iOS versions and expected note volumes need coverage?]
