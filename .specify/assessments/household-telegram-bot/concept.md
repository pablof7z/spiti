# Concept: Household Telegram bot

- **Slug**: household-telegram-bot
- **Created**: 2026-12-04
- **Recommended option**: A — Capture on request
- **Inputs**: [Intake](intake.md), [research](research.md), [problem definition](problem.md), and [household constitution](../../memory/constitution.md)

## Options

### Option A — Capture on request

- **Sketch**: In one topic in Household Mgmt Staging, an authorized person explicitly asks the Pi-backed bot to record one kind of household change the household chooses. For example, they ask it to capture an agreed task with its owner and timing when known. The bot shows the proposed Markdown change in that topic, applies it after confirmation to the designated staging record, and reports the confirmed outcome there. Ordinary chat stays quiet, and the household can pause the workflow.
- **Appetite**: Small. Budget days for one topic, one workflow, and one designated record. This is a spending limit. The earlier Pi and Telegram tests leave the complete household edit flow unverified. [Research, S6](research.md#prior-art)
- **Trade-offs**: A direct request makes intent clear and limits how much chat context the workflow needs. Requesting and approving an edit adds effort. Changes people forget to flag still have to be caught elsewhere. Both costs belong in the comparison with the current workflow. [Problem definition](problem.md#success-metrics)
- **Rabbit holes**: Supporting every household request, reconstructing old conversations, updating several linked records, and writing to production during the trial.

### Option B — Suggest changes from selected topics

- **Sketch**: The Pi-backed bot monitors conversations in explicitly enabled topics for a selected type of household change. When it sees a likely agreement, it asks an authorized person to confirm the proposed Markdown update. People continue the conversation in the same topic and can dismiss suggestions.
- **Appetite**: Medium. Budget weeks only if the household has repeated examples where asking explicitly would miss valuable updates. The effort of distinguishing a discussion from an agreement is unknown.
- **Trade-offs**: This could catch updates people forget to submit. It also brings more chat into scope and adds false suggestions, interruptions, and ambiguity about when a decision is final. Prior Family Hub etiquette favored silence in ordinary conversation. [Research, S2 and S8](research.md#evidence-against-the-idea)
- **Rabbit holes**: Reading across topics to infer context, tracking tentative agreements across days, adding reminders, and expanding from suggestions to autonomous actions.

### Option C — Keep the current workflow

- **Sketch**: Keep coordinating in Telegram and recording agreed changes by hand in the household's shared records. If the Markdown-backed todo app is still useful, include it in the comparison. A short sample of real updates can show what gets captured and how much work it takes. [Research, S2 and S4](research.md#market--context)
- **Appetite**: Small. No build. Spend at most days gathering a baseline if the household wants one.
- **Trade-offs**: This avoids a new service and new access to household messages. Copying, following up, and correcting records remain manual wherever they are required today. The extent of that effort is unknown. [Problem definition](problem.md#cost-of-inaction)
- **Rabbit holes**: Turning the baseline into a household process redesign or reviving adjacent apps before establishing the recurring need.

## Recommendation

Evaluate **Option A** against Option C. It exercises the requested Pi and Telegram workflow on one useful write and makes the result easy to check. Use synthetic or explicitly approved examples in Household Mgmt Staging, with a record and destination separate from Household Mgmt. Compare correct capture, active time including confirmation and corrections, and unwanted interruptions against the current process. Agree on what improvement would make the pilot worthwhile before enabling it in production. Option B becomes worth reconsidering if people repeatedly miss valuable updates because they have to ask. [Problem definition](problem.md#success-metrics) · [Household constitution](../../memory/constitution.md#core-principles)

## Out of Scope (for the recommended option)

- Passive analysis of ordinary group chat, unsolicited suggestions, and cross-topic context.
- Production activation during the pilot, general-purpose file changes, other household apps, and replacement of calendar, contact, or house-project workflows.
- School-message monitoring and scheduled reminders.

## Assumptions to Validate

- The household can name a recurring update worth capturing and a Markdown record it trusts. Task capture is an example, and the first workflow remains a household choice.
- Asking and confirming in Telegram takes sufficiently less effort than recording or correcting the same change by hand. Accuracy and acceptable interruption levels still need agreed targets.
- The household agrees who can request and confirm changes and what content may be read, retained, or shared with a model provider. [Household constitution](../../memory/constitution.md#core-principles)
- The bot can receive requests and report outcomes in the chosen staging topic. The relevant differences between General and named topics remain unverified. The staging trial should demonstrate the intended edit, blocked requests, failure and retry behavior, and room to correct an edit without exposing private message contents. [Household constitution](../../memory/constitution.md#data-and-environment-boundaries)
