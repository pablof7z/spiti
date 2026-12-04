# Tasks: Capture Household Tasks from Telegram

Inputs [spec](spec.md), [plan](plan.md), [design research](research.md), [data model](data-model.md), [contracts](contracts/telegram-pilot.md), and [quickstart](quickstart.md).

## Format: `[ID] [P?] [Story] Description`

Paths are relative to the repository root. `[P]` marks independent work after its listed prerequisites.

## Phase 1: Setup

- [X] T001 Set up the private Node 24 TypeScript app, npm scripts, exact Pi dependencies and lockfile, compiler options, and Git ignores in `.gitignore`, `apps/household-telegram/package.json`, `apps/household-telegram/package-lock.json`, and `apps/household-telegram/tsconfig.json`.

## Phase 2: Foundational

- [X] T002 Implement validated configuration and isolated operator paths in `apps/household-telegram/src/config.ts`. Map `Configuration.botId`, `Configuration.botUsername`, `Configuration.chatId`, `Configuration.topicId`, `Configuration.requesters`, `Configuration.confirmers`, `Configuration.operators`, `Configuration.provider`, `Configuration.model`, `Configuration.approvedFingerprints`, and `Configuration.directory` to [data-model.md](data-model.md#implementation-field-names). Keep credentials separate and reject unsafe staging paths.
- [X] T003 [P] Implement SQLite initialization, state, and replay receipts in `apps/household-telegram/src/task-store.ts`. Map `Pilot state.identity`, `Pilot state.paused`, `Pilot state.generation`, `Pilot state.earliestMessage`, `Outcome entry.messageKey`, `Outcome entry.kind`, `Outcome entry.disposition`, `Outcome entry.at`, `Outcome entry.reason`, and `Outcome entry.proposalId` to [data-model.md](data-model.md#implementation-field-names).
- [X] T004 [P] Implement the narrow Telegram transport in `apps/household-telegram/src/telegram.ts`, and `apps/household-telegram/src/webhook.ts` with bot identity checks, authenticated webhook intake, named-topic outbound routing, serialized handling, and bounded timeouts.

## Phase 3: User Story 1 - Capture an agreed task (Priority: P1)

**Goal** — Review and confirm one task in the designated staging topic.

**Independent test** — Send an eligible capture and confirmation through the handler. Check the preview, lack of a pre-confirmation write, correct reply route, and exactly one saved line. Exercise decline, clarification, and duplicate matches.

- [X] T005 [P] [US1] Write capture, preview, confirm, decline, and output-validation cases in `apps/household-telegram/test/capture.test.ts` and `apps/household-telegram/test/propose.test.ts` from [the contract](contracts/telegram-pilot.md).
- [X] T006 [P] [US1] Implement the tool-free Pi adapter and strict completed-turn parser in `apps/household-telegram/src/propose.ts`. Map the proposed `Markdown task.summary`, `Markdown task.owner`, `Markdown task.timing`, and `Markdown task.context` to [data-model.md](data-model.md#implementation-field-names) and the linked contract.
- [X] T007 [US1] Implement immutable preview persistence, staged record validation and duplicate matching, deterministic Markdown rendering, and the confirmed write in `apps/household-telegram/src/task-store.ts`. Map `Proposal.id`, `Proposal.requestKey`, `Proposal.generation`, `Proposal.authorId`, `Proposal.task`, `Proposal.previewDelivery`, `Proposal.baseDigest`, `Proposal.state`, `Proposal.intent` (`beforeDigest`, `afterDigest`, operation ID), `Proposal.resultDelivery`, and `Markdown task.operationId` to [data-model.md](data-model.md#implementation-field-names).
- [X] T008 [US1] Implement capture, preview, clarification, confirmation and decline dispatch in `apps/household-telegram/src/capture.ts`. Keep approved disclosure, route and actor checks ahead of any model call or write.

## Phase 4: User Story 2 - Keep the household in control (Priority: P1)

**Goal** — Enforce the single-topic, actor, fixture, and pause boundaries.

**Independent test** — Use the fake proposer and Telegram transport to prove ignored content never leaves the handler, stale or unauthorized confirmations cannot write, and a fresh request can succeed after resume.

- [X] T009 [P] [US2] Write boundary cases for off-topic and General traffic, anonymous senders, permissions, unapproved fixtures, pause, and delayed commands in `apps/household-telegram/test/boundaries.test.ts`.
- [X] T010 [US2] Complete durable pause/resume, generation invalidation, and fail-closed operator controls in `apps/household-telegram/src/capture.ts` and `apps/household-telegram/src/task-store.ts`.
- [X] T011 [US2] Wire preflight, commands, operator-only metadata inspection, and sterile failure reporting to the CLI in `apps/household-telegram/src/main.ts`; document config and credential injection in `specs/001-capture-household-tasks/quickstart.md`.

## Phase 5: User Story 3 - Recover from an uncertain or failed save (Priority: P1)

**Goal** — Preserve existing work and establish what happened before another write.

**Independent test** — Replay a confirmation, simulate a revision conflict and an interruption around replacement, and fail Telegram delivery after a saved task. Verify the record and status separately, including after a manual correction.

- [X] T012 [P] [US3] Write real SQLite/Markdown recovery and simulated delivery-failure cases in `apps/household-telegram/test/recovery.test.ts` and `apps/household-telegram/test/telegram.test.ts`.
- [X] T013 [US3] Complete restart reconciliation, uncertain attempt closure, independent Telegram result-delivery state, and replay after manual deletion in `apps/household-telegram/src/task-store.ts`, `apps/household-telegram/src/capture.ts`, and `apps/household-telegram/src/main.ts`.

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T014 Verify a clean install, typecheck, and full test suite on Node 24, then confirm the documented commands in `specs/001-capture-household-tasks/quickstart.md` match `apps/household-telegram/package.json`.
- [ ] T015 Run the live staging scenarios and manual baseline comparison from `specs/001-capture-household-tasks/quickstart.md` using the shared bot after enrolling the intended staging route and confirming fixture/model behavior. Record results with the guide's verification steps.

## Dependencies & Execution Order

- Setup T001 precedes configuration and foundations. T003 and T004 have distinct ownership and can run together after T002. Complete foundations before integrating the workflow.
- US1 is the smallest integrated slice. US2 hardens controls on that slice. US3 exercises durable recovery and transport errors. All three are P1 and required for live staging activation.
- Write each story's tests against its documented interfaces before adding that story's behavior. Local handlers and stores can be tested independently with fake external boundaries. Finish local verification before live activation.

## Parallel Example: User Story 1

After the foundations, T005 owns tests and T006 owns the Pi adapter. Write the tests against the documented proposal contract first. The Markdown and SQLite work remains in T007, followed by command orchestration in T008. US2 and US3 have separate test files and can be prepared independently of their implementation changes.

## Implementation Strategy

Demonstrate US1 locally, then complete US2 isolation and US3 recovery before testing Telegram. The staging pilot stays limited to one approved update type and one designated record. Staging topic enrollment and the manual baseline are activation inputs.

## Verification status

Local verification passed on Node 24.23.0 with a clean dependency install, type checking, and 18 tests. Pi also produced all three synthetic proposals through local Ollama on Kind2. The Kind2 service and shared Telegram webhook are deployed. T015 remains open until the staging topic is enrolled and the real Telegram task round trip is verified.
