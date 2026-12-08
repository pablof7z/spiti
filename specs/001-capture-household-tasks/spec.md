# Feature Specification: Capture Household Tasks from Telegram

**Feature Branch**: `master`

**Created**: 2026-12-04

**Status**: Draft

**Input**: [Household Telegram bot decision handoff](../../.specify/assessments/household-telegram-bot/decision.md), Option A, Capture on request.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Capture an agreed task (Priority: P1)

As an authorized household tester, I want to ask the bot in the authorized group to add an agreed task, review what it will write, and confirm the edit so we can find the task later without copying it from chat.

**Why this priority**: This is the first workflow that can demonstrate whether the bot reduces manual recordkeeping.

**Independent Test**: From the authorized group, request a task, inspect the proposed entry, confirm it, and verify that the expected entry appears once in the designated record.

**Acceptance Scenarios**:

1. **Given** an authorized group and an authorized requester, **when** they explicitly ask to record a new task, **then** the bot proposes an entry in that group that preserves the task and any supplied owner, timing, and relevant context. The shared record has no new entry before confirmation.
2. **Given** a pending proposal, **when** an authorized tester confirms that proposal in the authorized group, **then** the designated task record contains exactly one matching entry and the bot confirms the outcome in that group after the write succeeds.
3. **Given** a request with an unclear task or conflicting details, **when** the bot cannot make a faithful proposal, **then** it asks the authorized requester for the missing information in the authorized group and leaves the record untouched. An absent optional owner or due date is omitted.
4. **Given** a pending proposal, **when** an authorized tester declines it, **then** it can no longer be applied and the record stays as it was.

### User Story 2 - Keep the household in control (Priority: P1)

As a household operator, I want the pilot to act only on authorized requests in the selected group, and I want to be able to pause it so unrelated conversation and other records stay outside the workflow.

**Why this priority**: The group is for conversation. Participation in a Telegram group alone gives someone no permission to edit household records.

**Independent Test**: Exercise ordinary text conversation, an unauthorized request or confirmation, and a request from a different group. Pause the pilot with a proposal pending and attempt to confirm it.

**Acceptance Scenarios**:

1. **Given** ordinary text conversation in the selected group, a request from another chat, or a request by an unauthorized participant, **when** those messages arrive, **then** the bot takes no action, gives no reply, and excludes their content from agent processing and diagnostic logs.
2. **Given** a proposal visible in the selected group, **when** a person without confirmation permission tries to confirm it, **then** the proposal stays pending and the record is unchanged.
3. **Given** a proposed edit that names a different record or places a new instruction inside the task text, **when** the workflow evaluates it, **then** only a valid task entry in the authorized task record is eligible for confirmation and application.
4. **Given** the household operator has paused the workflow, **when** a new request or a confirmation arrives, **then** no task is added. Resuming requires a new request for any proposal left unapplied before the pause.
5. **Given** household content has no approval for disclosure to an external model provider, **when** a capture request would require that disclosure, **then** the content stays within the approved boundary and no edit is applied through that request. Diagnostic logs omit the request and record contents by default.

### User Story 3 - Recover from an uncertain or failed save (Priority: P1)

As a household tester, I want to know whether a confirmed task was saved and be able to correct it so a retry or a simultaneous edit cannot create cleanup work.

**Why this priority**: A shared record is useful only if it preserves existing work and the household can trust reports about changes.

**Independent Test**: Repeat a confirmation, make a conflicting manual edit, and simulate a failed save and an undelivered confirmation reply. Inspect the record and operator-visible outcome for each case.

**Acceptance Scenarios**:

1. **Given** an approved proposal has already been applied, **when** the same request or confirmation is delivered again, **then** there is still one task entry for that proposal.
2. **Given** the record changed after the proposal and applying it could overwrite existing work, **when** a tester confirms it, **then** existing work is preserved and the tester is told a fresh proposal is needed.
3. **Given** an approved edit cannot be saved, **when** the attempt ends, **then** no success is reported. The authorized tester can distinguish a failed or uncertain attempt from a confirmed save.
4. **Given** the task was saved but the outcome reply could not be delivered, **when** the tester checks the outcome or repeats the confirmation, **then** the applied entry is identifiable and the record still has just one entry for the proposal.
5. **Given** a completed addition, **when** an authorized operator needs to correct it, **then** they can identify and manually amend or remove just that addition without accessing the original chat message.

### Edge Cases

- A request repeats an existing task in a new message. The review should identify a clear match and ask the requester to resolve it before proposing a new entry. An uncertain match merits clarification.
- An edit to the source message after a proposal was shown does not change the proposal being confirmed. A different edit requires a fresh proposal and confirmation.
- If the designated record is missing or unavailable, the bot reports an unsuccessful save in the authorized group when it can reach it. It does not choose another destination.
- The bot serves Household Mgmt and the dedicated Brain dump group by their exact Telegram chat IDs. Verification exercises both routes and one unrelated chat.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The pilot MUST accept task requests from authorized participants in its configured groups. Replies MUST stay in the originating group. Ordinary text conversation in Household Mgmt, requests from unrelated chats, and input from unauthorized participants MUST trigger no response, agent processing, or record change.
- **FR-002**: The bot MUST show the proposed task before writing it. The entry MUST preserve the requested task and any supplied owner, timing, and relevant context. The bot MUST omit unknown optional details, ask the authorized requester about ambiguity that affects the entry, and flag clear or uncertain matches that could produce a duplicate.
- **FR-003**: The pilot MUST require explicit confirmation of the displayed proposal from someone with confirmation permission in the same group. A declined, conflicted, completed, or paused proposal MUST be ineligible for a subsequent write. A change to the proposed content MUST require a new confirmation.
- **FR-004**: The pilot MUST check request and confirmation permissions and enforce the permitted action and record before any corresponding agent access or write. Chat and proposed content MUST be treated as data. The only supported edit is adding a new task entry to the designated, human-editable task Markdown record after validation. The pilot MUST discard events outside the configured groups before media download, model use, or storage and restrict writes to the configured task record.
- **FR-005**: An authorized household operator MUST be able to pause and resume the workflow. The pause MUST prevent new work and further changes from proposals that remain unapplied when it takes effect. Resuming MUST require new requests for those proposals.
- **FR-006**: Repeated delivery of a request or confirmation MUST have one logical outcome. When the outcome is uncertain, the bot MUST establish whether the edit was applied before attempting another write for the same proposal. A failed save or conflict MUST preserve existing work. The bot MUST surface conflicts and report success only after confirming the change was saved.
- **FR-007**: Authorized operators MUST be able to distinguish pending, completed, blocked, failed, and uncertain attempts, including a save whose reply failed. A completed addition MUST leave enough information to identify and manually correct or reverse that specific entry while preserving other changes.
- **FR-008**: Text capture in Household Mgmt MUST use synthetic or explicitly approved examples. Authorized voice notes and Brain dump text are processed locally. The pilot MUST document the data it uses, retains, and discloses, and use only the minimum content needed to produce the reviewed entry. Any disclosure to an external model provider MUST be authorized for the workflow and data. Diagnostic logs MUST omit message bodies and private record contents by default. Change history MUST support correction without storing source chat text for that purpose. Credentials MUST stay out of version control, logs, and agent context.
- **FR-009**: Verify the workflow through the authorized group with repeatable checks for successful edits and reply routing, blocked requests, pause, failure, replay, and conflicting edits. Verify that another chat cannot invoke the workflow or receive its replies and that production records are inaccessible to the pilot.

- **FR-010**: While active, the pilot MUST transcribe new voice notes from authorized requesters on Kind2 and pass the text to local Pi with speech-to-text provenance. Pi can ignore ordinary voice conversation, ask for clarification, or propose a task. A voice-derived preview identifies its source and requires explicit confirmation. Temporary audio and transcripts are removed after the attempt.
- **FR-011**: While active, the pilot MUST pass new plain text from authorized requesters in Brain dump to local Pi as `telegram_text_note`. The bot shows a preview for a clear task and stays quiet for text notes that do not yield a proposal. Confirmation or decline is accepted in the source group.

### Key Entities *(include if feature involves data)*

- **Task entry**: The agreed task and any known owner, timing, and relevant context in the one shared task record.
- **Proposed edit**: The exact entry shown for approval, its intended record, and its outcome from review through completion, rejection, or failure.
- **Pilot scope**: The selected authorized group and record, the people allowed to request, confirm, or operate the pilot, and whether the workflow is paused.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: On the agreed set of at least three representative examples, an authorized tester confirms each correct proposal and finds exactly one correct task per example in the shared record by the agreed cutoff. Every confirmed outcome goes to the originating group.
- **SC-002**: For the agreed examples, record active time for manual capture and bot-assisted capture, counting review, confirmation, and corrections. The proposed bar for continuing beyond the pilot is lower median active time with no decline in correct capture against the same examples and cutoff.
- **SC-003**: Across the permission boundary and recovery cases, see zero unauthorized record changes, zero duplicate entries from repeated deliveries, zero false success reports, and zero replies to ordinary text conversation. Record any other interventions testers consider unwelcome during the pilot.
- **SC-004**: Each tester completing a successful scenario can locate the saved entry from the confirmed outcome. An authorized operator can identify and correct the entry in one recovery exercise while preserving other entries.

## Assumptions

- **Pilot default** — The selected workflow is adding a single agreed task, based on the prior Markdown-backed task workflow. Task completion, assignment changes to existing tasks, broader recordkeeping, passive monitoring, unsolicited suggestions, cross-group context and scheduled reminders are outside this pilot. [Research](../../.specify/assessments/household-telegram-bot/research.md#users--demand)
- **Testers and permissions** — One designated household operator can run the initial exercises. A tester may confirm their own request when the operator explicitly grants both permissions. Record the actual roles, selected group, target record, and examples before enabling the pilot.
- **Telegram dependency** — Pablo reported that the bot is an admin in the configured group. Verify actual request and reply visibility there. The feature uses the requested Pi harness for interpreting in-scope requests and preparing proposed changes. Default examples are synthetic and any external disclosure of household content requires prior workflow-specific authorization. [Intake](../../.specify/assessments/household-telegram-bot/intake.md)
- **Evaluation defaults** — Three examples are a minimum for the pilot exercise. The manual baseline, cutoff, and household decision on meaningful improvement are still to be established. The comparison uses the same examples in both paths and rollout beyond the pilot requires approval. [Decision handoff](../../.specify/assessments/household-telegram-bot/decision.md)
