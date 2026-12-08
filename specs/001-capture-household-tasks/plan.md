# Implementation Plan: Capture Household Tasks from Telegram

**Branch**: `master` | **Feature**: `001-capture-household-tasks` | **Date**: 2026-12-04 | **Spec**: [spec.md](spec.md)

**Input**: [Task capture spec](spec.md) and [household constitution](../../.specify/memory/constitution.md)

## Summary

An authorized tester in one authorized Telegram group requests a task, reviews a Pi-generated proposal, and confirms one addition to a task Markdown record. The service owns Telegram routing, fixture approval, confirmation, and writing. Pi interprets approved capture text and locally transcribed voice notes and has no access to the record. A local SQLite ledger tracks state across restarts. Markdown remains the task source of truth.

## Technical Context

| Area | Choice |
| --- | --- |
| Language and runtime | TypeScript, Node.js 24 LTS, npm lockfile. |
| Primary dependencies | Pi Agent Core and Pi AI `1.8.0`, Telegram Bot API over built-in `fetch`, and `node:sqlite`. Pin the operator-approved provider and model at startup. |
| Storage | One private local task directory containing `tasks.md`, the SQLite state file, and transient same-directory write files. Use SQLite rollback journaling in `DELETE` mode with `synchronous=EXTRA` and clear terminal candidate fields with `secure_delete=ON`. |
| Testing | `node:test` with fake external boundaries and a temporary real SQLite/Markdown store. Use a dedicated bot and fixture record for the live checks. |
| Target platform | Kind2 (Debian), one local task directory, one persistent systemd service, and HTTPS terminated by Caddy. |
| Project type and scope | One app under `apps/household-telegram/`, one authenticated webhook, one group, one operation, one task record. |
| Performance goal | Set the pilot cutoff with the household. Compare capture accuracy and median active time including review and correction against the same manual examples. Use bounded model calls and network timeouts. |
| Constraints | Existing shared bot identity with group routing and role checks, synthetic or approved test fixtures, no tools in Pi, and a cooperative pause-before-edit rule for human saves. |

## Constitution Check

| Principle | Planning gate | Phase 1 recheck |
| --- | --- | --- |
| Household control | Pass. The spec defines explicit requests, confirmation and operator pause. | The contract binds commands to one authorized group and numeric roles. Confirmation applies the preview in the current generation. Pause invalidates unapplied proposals and resume accepts only fresh messages. |
| Privacy by default | Pass. Data access and external disclosure can be limited to approved fixtures. | The host gates Pi input by approved fixture fingerprint. The Pi agent receives only the approved task text. Logs and receipts omit source chat contents and credentials. |
| Clear app ownership | Pass. The app owns one workflow and one record. | The proposal is structured data. The task Markdown stays human-editable, and SQLite retains only workflow state and metadata needed to recover. |
| Reliable and reversible changes | Pass under the pilot's cooperative writing boundary. | The store validates revision, records write intent, syncs and verifies replacement, and preserves a terminal outcome across retries. The operator pauses and checks recovery status before any manual save. |
| Verification on real workflows | Pass. Live acceptance and local failure tests can cover the spec. | The quickstart pairs the live success and boundary checks with repeatable storage, retry, and transport-failure cases. |

The design passes the planning gates. Live workflow verification and the comparison with manual capture are pending. The project owner authorized the shared bot to receive updates from both groups. The app drops all updates outside the enrolled group before model use or persistence. [Design research](research.md#telegram-transport-and-interaction)

## Project Structure

### Documentation (this feature)

```text
specs/001-capture-household-tasks/
├── plan.md
├── research.md
├── data-model.md
├── contracts/telegram-pilot.md
└── quickstart.md
```

### Source Code (repository root)

```text
apps/household-telegram/
├── package.json
├── package-lock.json
├── tsconfig.json
├── src/
│   ├── main.ts           # Startup and local operator commands
│   ├── config.ts         # Operator configuration and underlying path checks
│   ├── transcribe.ts     # Local Whisper voice transcription
│   ├── telegram.ts       # Bot API identity checks and group replies
│   ├── webhook.ts        # Authenticated HTTP update intake
│   ├── enrollment.ts    # One-time authorized group binding
│   ├── capture.ts        # Requests, roles, proposal review, pause and outcomes
│   ├── propose.ts        # Tool-free Pi session and validated task suggestion
│   └── task-store.ts     # Markdown, durable workflow state and reconciliation
└── test/
```

**Structure decision** — Bundle the pilot as a single standalone app. The Telegram boundary understands messages and routing. The capture workflow owns authorization and approval rules. The task store owns the authorized record, byte revisions, and recovery. The Pi adapter receives one approved string and returns typed fields or a clarification reason. It has no reference to Telegram or storage.

## Design Artifacts

- [Research and technical decisions](research.md)
- [Data and lifecycle model](data-model.md)
- [Telegram, Pi, and operator contract](contracts/telegram-pilot.md)
- [Local checks and live pilot quickstart](quickstart.md)
