# Problem Definition: Spiti+ Hooks

- **Slug**: hooks
- **Created**: 2026-12-15
- **Inputs used**: intake.md | research.md

## Problem Statement

When a user edits or replies to a note in Spiti+ (on iPhone, iPad, or Mac)—such as answering a decision or plan doc tagged for an agent—there is no automated way to trigger a local command or notify a Mosaico agent, forcing manual handoffs between Spiti+ and agent sessions.

## Affected Users & Stakeholders

- **Users**: Pablo (and household operators running `spiti daemon`) who review plans, decisions, and notes in Spiti+ across iPhone, iPad, and Mac and want edits to trigger downstream automations like Mosaico agent notifications.
- **Stakeholders**: Pablo (product owner and operator).

## Goals

- Automatically detect note create/update/delete events across synced groups in `spiti daemon` in near-real time (including edits made on iPhone/iPad/Mac Spiti+).
- Match events against explicit, user-configured hook rules scoped by group, path glob, event type, and YAML frontmatter properties (e.g., `mosaico`, `session_id`, `status`).
- Prevent feedback loops by ignoring daemon-local and agent-authored edits by default, debouncing rapid typing bursts, and deduplicating unchanged content.
- Execute hooks safely (explicit `argv` array, no shell injection, structured JSON payload on stdin, timeout + concurrency limits) and asynchronously so sync/RPC never stalls.
- Provide full operator control and observability: per-hook `enabled` flag, global `hooks_enabled` pause toggle, `spiti hooks list`, `spiti hooks test` (dry-run/live test), and privacy-safe `spiti hooks log` (no private note bodies in logs).
- Provide a ready-to-use Mosaico integration pattern/recipe so replying to a note with `mosaico:` frontmatter notifies the target agent automatically.

## Non-Goals

- Running arbitrary shell commands inside the iOS app sandbox.
- Embedding an LLM runtime or hardcoded Mosaico client inside `notes-peer` (hooks stay generic and invoke external executables like `mosaico` or user scripts).
- Bidirectional webhook server / remote HTTP callbacks from Kind2 in v1.

## Success Metrics

- A remote edit synced to `spiti daemon` matching a configured hook fires the hook once within `debounce_secs + 1s` with accurate JSON metadata (group, path, event, author, frontmatter, diff summary) (baseline: manual copy/paste or manual `mosaico` command).
- Local `spiti edit` / agent-authored edits do NOT trigger hooks when `ignore_local` / `ignore_agent_edits` are enabled (0 feedback loops).
- All host Rust tests (`tools/bazelw test //...`) and formatting checks (`tools/bazelw build --config=fmt-check //...`) pass, including end-to-end tests with disposable stores and mock hook executables.

## Cost of Inaction

Every review doc, plan reply, or status update in Spiti+ requires manual human relay to wake up or inform the relevant Mosaico agent, breaking the asynchronous review loop.

## Open Questions

- None blocking; all security, privacy, debounce, and loop-prevention requirements are well-defined by the Household Apps Constitution.
