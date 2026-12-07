# Decision: Household Telegram bot

- **Slug**: household-telegram-bot
- **Decided**: 2026-12-04
- **Verdict**: go
- **Artifacts reviewed**: [Intake](intake.md), [research](research.md), [problem definition](problem.md), [concept](concept.md), and [household constitution](../../memory/constitution.md)

## Scorecard

| Criterion | Rating | Justification |
| --- | --- | --- |
| Problem validity | adequate | Pablo requested the workflow after working with actual household records and asking for corrections. Current frequency and Marina's needs remain unverified. [Research, S1–S4](research.md#users--demand) |
| Evidence strength | adequate | Prior records and direct requests support trying one workflow. Current demand and benefits are unmeasured, and the archive only covers parts of the proposed interaction. [Research](research.md) |
| Value vs. inaction | unknown | The documented manual and Markdown-backed workflows remain the comparison. Current capture quality, time spent, and the added effort of confirmation have no baseline. [Problem definition](problem.md#success-metrics) |
| Feasibility / appetite | adequate | Option A budgets days for one topic, one workflow, and one task record. Prior Pi and Telegram tests support the approach. The complete request-to-edit flow still needs workflow verification. [Concept](concept.md#option-a--capture-on-request) · [Research, S6](research.md#prior-art) |
| Strategic fit | strong | A small, explicitly triggered workflow with a human-editable Markdown record and explicit destination approval aligns with the household constitution. [Constitution](../../memory/constitution.md#core-principles) |
| Risk posture | adequate | Explicit requests, confirmation before edits, a pause control, and explicit destination approval bound the main risks for specification. Topic routing, authorization, privacy, and recovery still require verification. [Concept](concept.md#assumptions-to-validate) · [Constitution](../../memory/constitution.md#data-and-environment-boundaries) |

## Verdict & Rationale

**Go to specification for Option A, Capture on request.** Prior household recordkeeping and rework establish a concrete problem. The Pi and Telegram precedents make a bounded pilot credible. Net value over the current workflow is unknown, so the pilot should measure it with a real example and a manual comparison before any production decision. This verdict advances the bounded pilot to specification. [Research](research.md#prior-art) · [Concept](concept.md#recommendation)

## Handoff to `$speckit-specify`

- **Problem** — When a conversation changes a household task, routine, or handoff, the agreed details need to reach a shared record people can rely on, with less copying and correction. [Problem definition](problem.md#problem-statement)
- **Chosen approach** — In one authorized Telegram topic, an authorized person explicitly asks the Pi-backed bot to capture one type of update. The bot proposes a Markdown edit, waits for confirmation, applies it to the designated task record, and reports the confirmed outcome in that topic. The household can pause the workflow. [Concept](concept.md#option-a--capture-on-request)
- **In scope** — One chosen workflow, one authorized topic, one designated task record, and synthetic or explicitly approved examples. Carry forward household authorization, minimum data use, reversible edits, and verification of success, blocked actions, failures, retries, and topic routing. [Concept](concept.md#assumptions-to-validate) · [Constitution](../../memory/constitution.md#core-principles)
- **Out of scope** — Production activation, passive analysis of ordinary chat, unsolicited suggestions, cross-topic context, general-purpose file changes, other household apps, replacing broader recordkeeping workflows, school-message monitoring, and scheduled reminders. [Concept](concept.md#out-of-scope-for-the-recommended-option)
- **Success metrics** — Correct capture rate by an agreed time, active effort per update including confirmation and correction, and interventions the household flags as unwelcome. Establish the manual baseline and agree on a meaningful improvement before judging the pilot. [Problem definition](problem.md#success-metrics)
- **Open questions** — Which recurring update and record should the pilot use? What is a representative correct edit, and which conventions should carry forward? Who can request, confirm, or pause it? Which authorized topic and approved examples should be used? What household content may be read, retained, or shared with a model provider, and who sets those limits? What results justify production use? Verify event visibility in General and named topics as relevant to the chosen authorized topic. [Problem definition](problem.md#open-questions) · [Concept](concept.md#assumptions-to-validate)
