# Decision: Specify Markdown editing and document properties

- **Slug**: markdown-and-properties
- **Decided**: 2026-12-05
- **Verdict**: go
- **Artifacts reviewed**: [Intake](intake.md), [Research](research.md), [Problem](problem.md), [Concept](concept.md)

## Scorecard

| Criterion | Rating | Justification |
| --- | --- | --- |
| Problem validity | Adequate | The owner requested concrete editing and assignment capabilities that are absent from the current writing flow. [Problem](problem.md#problem-statement) |
| Evidence strength | Adequate | A direct owner request, primary iPhone and Markdown references, and a focused check of the existing sync behavior support a specification. Household usage and the proposed UI remain untested. [Research](research.md) |
| Value vs. cost of inaction | Adequate | A tappable checklist and unambiguous people fields improve the requested writing flow. Manual text still works for simple notes. [Problem](problem.md#cost-of-inaction) |
| Feasibility / appetite | Adequate | The proposed controls have native precedents available on iOS 17. A stable household member roster and valid property merges require focused design work within a medium appetite. [Concept](concept.md#option-b--an-editing-toolbar-and-a-dedicated-properties-screen) |
| Strategic fit | Strong | The concept extends local-first collaborative notes, keeps the document readable as text, and keeps household information within the existing sharing boundary. [Constitution](../../memory/constitution.md) · [Collaborative iOS Notes spec](../../../specs/002-collaborative-ios-notes/spec.md#functional-requirements) |
| Risk posture | Adequate | The two consequential risks are specific and testable. A member must resolve to the same person across devices, and a merge must yield one valid value for a single-valued property while retaining independent changes and recoverable submissions. [Research](research.md#data--constraints) |

## Verdict & Rationale

**Go to specification.** The problem and proposed scope are sufficiently grounded for a focused iPhone feature. Apple’s editing patterns support keyboard-adjacent formatting and a compact document toolbar. The current text merger can produce duplicate assignee keys, and current installation names and live peers cannot serve as durable people choices. Carry both into the specification as acceptance conditions. [Concept](concept.md#recommendation) · [Research](research.md#data--constraints)

## Handoff to Spec Kit specification

- **Problem** — Household members need to make notes actionable and know whom they refer to or who is responsible while writing and sharing offline-capable notes.
- **Chosen approach** — Use an editing toolbar with **Format** for bold and bullets, direct **Checklist** access, and **@** or **Mention** for choosing a household member. Use a top-right **Properties** button to open the note’s grouped form. [Concept](concept.md#option-b--an-editing-toolbar-and-a-dedicated-properties-screen)
- **In scope** — Bullets, bold, tappable checklists, references to group members, and per-document frontmatter with full custom text property editing. Auto-fill **Created by** on creation when the current member is known and allow correction through a member picker. Provide one optional **Assigned to** choice from the same household roster. Keep the note body and its title distinct from frontmatter. Preserve offline writing, existing notes, and concurrent independent edits.
- **Out of scope** — General rich text, full Markdown coverage, notification delivery, multiple assignees, and arbitrary nested or typed frontmatter editing.
- **Success measures** — On a compact iPhone, a member can find the toolbar, format and check an item, and find and edit Properties without coaching. In a synthetic two-device trial, a mention and assignment resolve to the intended people even with duplicate names, note and property changes survive offline reopen and catch-up, and overlapping assignment edits converge to one valid value with recoverable work. Review accessibility and keyboard behavior in the running build. [Problem success metrics](problem.md#success-metrics) · [Native UI review](../../../apps/ios/DESIGN.md#review-a-running-build)
- **Carry forward** — Specify enrollment and offline roster behavior, including a missing current member, rename, and departure. Specify legacy and malformed frontmatter handling, normalization and conflicting-property recovery. Validate the recommended creator correction, single assignee, and mention-without-notification defaults with a representative household note.
