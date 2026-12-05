# Problem Definition: Write actionable household notes

- **Slug**: markdown-and-properties
- **Created**: 2026-12-05
- **Inputs used**: [Intake](intake.md) and [Research](research.md)

## Problem Statement

When household members turn a note into a list of things to do or bring, they need to distinguish items, mark progress, and make it clear who is being addressed or who is responsible. Today the shared plain-text note can describe those things in prose, but it has no first-class way to act on a checklist or look up a note’s creator, assignee, and other properties without reading the body. [Intake](intake.md) · [Research](research.md#users--demand)

## Affected Users & Stakeholders

- **Note author or editor** — needs to write and organize a note on iPhone, including while disconnected.
- **Household collaborator** — needs to see progress, recognize a reference to a household member, and identify the note’s responsible person or creator.
- **Pablo** — raised the request and supplied the initial product requirements. [Intake](intake.md)

## Goals

- Make bullets, checklist items, and emphasis easy to create while writing. Let a reader see and update checklist progress.
- Let a writer refer unambiguously to a household member and let the reader see who was referred to.
- Let a member view, add, change, and remove a note’s properties from the open note, including text properties, automatic creator attribution on creation, and member selection for the built-in people fields.
- Preserve the ability to write, reopen, and resume offline, then catch up without losing independent changes or misidentifying people. [Current offline and sync requirements](../../../specs/002-collaborative-ios-notes/spec.md#functional-requirements)

## Non-Goals

- A general rich-text suite or a complete Markdown authoring environment.
- A task manager, reminders, or a new messaging and notification workflow. A notification remains a product choice outside this assessment’s initial scope.
- New document-sharing permissions driven by editable note properties.

## Success Metrics

| Signal | Current baseline | Proposed verification |
| --- | --- | --- |
| Discover editing and property actions | The requested controls are absent | Give a household member a synthetic note on a compact iPhone and observe whether they can add a bullet, add and check an item, bold text, and find the note’s properties without coaching. Capture hesitation and any blocked step. |
| Correct people and properties | The reviewed pilot identifies installations and live peers | In a two-device trial, create a note, select a mention and assignee, and create, rename, and delete a custom property. Verify that same-name people remain distinguishable and the other device shows the intended members and property values after catch-up. |
| Offline correctness | The current spec requires offline reopen, recoverable edits, and device convergence | While offline, edit the body and properties, then reopen. Perform independent concurrent edits and an overlapping assignment on another device. Verify independent work survives, the assignment has one valid outcome on both devices, and recoverable submissions remain available. |
| Existing note continuity | Existing plain-text notes supply their own title and preview | Open older notes with and without recognizable frontmatter. Verify the title and preview reflect the body, and editing one property preserves the body and unrelated properties. |

These are proposed acceptance observations. Household task completion rates and time savings are unknown. [Research gaps](research.md#gaps--open-questions)

## Cost of Inaction

Members can keep writing bullets, checklist markers, names, and key/value lines by hand. Progress and assignment remain conventions readers must interpret. Existing plain-text editing and sync continue to serve simple notes. The household cost of those manual conventions is unmeasured. [Research](research.md#market--context)

## Open Questions

- [NEEDS CLARIFICATION: Which example note and recurring task should anchor the first household trial?]
- [NEEDS CLARIFICATION: How should a known household member be distinguished when names match or when an installation is added or replaced?]
- [NEEDS CLARIFICATION: What creator and assignment behavior should apply to existing notes, unavailable people, and a first offline launch?]
- [NEEDS CLARIFICATION: Which property formats are already present, and how should a member recover a property edit when two people change the same value?]
