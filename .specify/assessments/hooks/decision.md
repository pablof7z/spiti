# Decision: Spiti+ Hooks

- **Slug**: hooks
- **Decided**: 2026-12-15
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Solves the missing user-action → agent-action bridge when replying to plans/docs in Spiti+ across iPhone, iPad, and Mac. |
| Evidence strength | strong | Codebase verified: `spiti daemon` already runs via launchd with `mosaico` on `PATH`, `CheckpointStore` already tracks `RoomChangeLog` + `source`, and `history.rs` already extracts author and `agent_session_id`. |
| Value vs. inaction | strong | Eliminates manual handoffs between Spiti+ notes and Mosaico agents while staying generic for any future automation. |
| Feasibility / appetite | strong | Clean, contained changes in `crates/notes-peer` (expose `RoomChangeLog`) and `apps/backend` (hook matcher/debouncer/runner + `spiti hooks` CLI). |
| Strategic fit | strong | Directly satisfies Constitution Principles I–V (explicit opt-in rules, pause toggle, privacy-safe logs, no shell injection, verifiable on disposable stores). |
| Risk posture | strong | Key risks (feedback loops, typing-burst storms, hung processes, command injection, body leakage in logs) are structurally mitigated. |

## Verdict & Rationale

**Go.** High strategic value and clean architectural fit inside `spiti daemon`. Proceed directly to `$speckit-specify`.

## If go — Handoff to `$speckit-specify`

- **Problem**: Edits and replies in Spiti+ cannot automatically trigger local commands (such as Mosaico agent notifications).
- **Chosen approach**: Option A — Event-Driven Hook Engine in `spiti daemon` + `spiti hooks list/test/log` CLI.
- **In scope / out of scope**: Public `RoomChangeLog` subscription in `notes-peer`, declarative hook rules (`group`, `events`, `paths`, `frontmatter`, `ignore_local`, `ignore_agent_edits`, `debounce_secs`, `timeout_secs`, `command` argv), stdin JSON payload + `SPITI_*` env vars, privacy-safe JSONL execution log, `spiti hooks` CLI, and a documented Mosaico integration recipe. Out of scope: iOS-side hook execution, GUI hook editor, HTTP webhooks.
- **Success metrics**: Remote edits trigger matching hooks once after debounce; local/agent edits are ignored by default; `tools/bazelw test //...` passes with end-to-end hook tests.
- **Carried-forward open questions**: None blocking.
