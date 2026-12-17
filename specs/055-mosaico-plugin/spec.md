# Feature Specification: Mosaico Compiled Plugin (`055-mosaico-plugin`)

**Feature Branch**: `055-mosaico-plugin`
**Created**: 2026-12-17
**Status**: Draft (Planning)
**Depends On**: `054-plugin-architecture`
**Source**: `projects/spiti/ideas/plugins/mosaico-plugin` (Spiti+ Personal group)

## Summary

Implement the first real compiled Spiti+ plugin — **`mosaico`** (`plugins/mosaico/`) — on top of the `054-plugin-architecture` host contracts. The plugin talks directly to the local Mosaico daemon over its NDJSON Unix domain socket (`~/.mosaico/daemon.sock`) with zero Mosaico-specific code inside Spiti+ core, giving Mac Catalyst (`Personal` group) users live virtual channels and sessions in the sidebar, a docked Agent Inspector tab for replying to agents directly beside a spec, ephemeral + permanent `@`-mentions, live ```` ```mosaico ```` roster cards, and `⌘P` Mosaico commands.

## User Scenarios & Testing

### User Story 1 — Virtual Mounted Channels & Live Sessions in Sidebar (Priority: P1)
As a Spiti+ Mac user with `mosaico` enabled in `Personal`, I want `/projects/spiti/mosaico` (or any mounted path) to lazily list Mosaico channels (e.g. `#household`, `#household/android`) and active sessions (`sessions/quill-964-agy`) so I can inspect agent chatter and reply inside Spiti+ tabs or split panes.

**Acceptance Scenarios**:
1. Expanding `/projects/spiti/mosaico` lazily fetches `channels` (`channel_list`) and `sessions` (`operator_sessions`) over `daemon.sock` without blocking the main thread or writing anything to Loro.
2. Opening a channel path renders recent messages (`channel_search`) and streams new updates (`tail` via `poll_delta`), with a composer that sends a signed reply targeting an `@agent` via `session_send`.
3. Opening a session path renders session status, workspace/channel bindings, recent messages, and a direct reply composer (`session_send`).
4. When the Mosaico daemon is stopped or unreachable, the view degrades cleanly to a native `ContentUnavailableView` (*"Mosaico daemon unavailable"*) without crashing or blocking Loro notes.

### User Story 2 — Docked Mosaico Inspector Tab for Direct Agent Replies (Priority: P1)
As a user reading a work note (such as a spec with `mosaico-agent: <handle>`), I want to open the native `.inspector(isPresented:)` and switch to the **Mosaico** tab to see the bound agent's live state and send it a direct reply without leaving the note.

**Acceptance Scenarios**:
1. On a note with `mosaico-agent` (or when `mosaico` is enabled in the group), the Inspector segmented picker shows `Info | Mosaico`.
2. The `Mosaico` tab shows the bound agent's live state (`working`/`idle`/`offline`), title/activity, recent messages, and a direct reply composer sending via `session_send`.
3. On a group where `mosaico` is disabled (`Household`), no `Mosaico` tab appears.

### User Story 3 — `@`-Mentions (Ephemeral Sessions + Permanent Agents) & `⌘P` Commands (Priority: P2)
As a user, I want typing `@` in a note to offer both active ephemeral Mosaico sessions (`operator_sessions`) and permanent configured agents (`agent_inventory`) alongside household members, and `⌘P` to offer Mosaico commands.

**Acceptance Scenarios**:
1. Typing `@` lists `Active in Mosaico` (ephemeral sessions) and `Permanent Agents` (`agent_inventory`) in grouped sections of `SegmentedAutocompletePopover`, inserting `[@handle](spiti-entity:mosaico:<handle>)` without modifying `.household.json`.
2. Opening `⌘P` surfaces `Mosaico: Open Mounted Channels` and `Mosaico: Refresh Roster` when enabled in the group, and hides them when disabled.

### User Story 4 — Live ```` ```mosaico ```` Fenced Roster Block (Priority: P2)
As a user, I want a ```` ```mosaico ```` fenced code block in a project `README` to render a live read-only roster of active agents for that workspace without modifying the underlying Markdown.

**Acceptance Scenarios**:
1. When `mosaico` is enabled, a ```` ```mosaico ```` block renders live active/idle agents from `operator_sessions`.
2. When `mosaico` is disabled or on iOS without the plugin compiled in, the exact same block renders as a standard Markdown code block.

## Functional Requirements

- **FR-001 (Strict Plugin Isolation)**: All Mosaico protocol types, socket IPC, signing key resolution, and SwiftUI views MUST live exclusively under `plugins/mosaico/` (depending only on leaf `crates/spiti-plugin-api` and `apps/ios/SpitiPluginKit`). Zero Mosaico-specific code or hardcoded `"mosaico"` checks in Spiti+ core.
- **FR-002 (Direct NDJSON Socket IPC)**: `plugins/mosaico/rust` MUST speak directly to `$MOSAICO_HOME/daemon.sock` (default `~/.mosaico/daemon.sock`) using Mosaico's NDJSON protocol (`protocol: 72` handshake without sending `PleaseExit` on skew) for `channel_list`, `channel_search`, `tail`, `operator_sessions`, `agent_inventory`, `session_send`, and `dispatch`.
- **FR-003 (Local-Only Signing Key Hygiene)**: Signing keys for `session_send` / `dispatch` MUST be resolved strictly locally in `plugins/mosaico/rust` (`MOSAICO_NSEC` env → `~/.spiti/daemon/mosaico-dispatch.nsec` → `~/.mosaico/config.json` `userNsec`; NEVER `mosaicoPrivateKey` since Mosaico filters out `backend_pubkey` messages), NEVER stored in synced `.settings.json`, NEVER crossed over UniFFI into Swift/UI, and NEVER logged.
- **FR-004 (Platform Scoping)**: `plugins.yaml` marks `mosaico` as `platforms: [macos, daemon]` so iOS/Android builds omit `plugins/mosaico` cleanly while still recognizing synced mounts via `UnavailablePlugin(NotCompiled)`.
- **FR-005 (Live Verification)**: After enabling `mosaico` in Pablo's `Personal` group (with `Household` left disabled), verify end-to-end against the real running `~/.mosaico/daemon.sock` that channels, sessions, mentions, inspector, and commands work live.

## Non-Goals

- No standalone arbitrary channel broadcast without a session target (Mosaico's `channel_send` RPC requires a session `CallerAnchor`; channel replies target an `@agent` via `session_send`).
- No replacing or deleting `~/.spiti/daemon/hooks.json` scripts automatically (avoid double-dispatch; daemon hook subscriber stays opt-in).
- No iOS or Android Mosaico runtime (Mac Catalyst + daemon only).

## Constitution Alignment

- **I. Household Control**: Disabled by default; enabled only in `Personal` (`Household` untouched). All writes (`session_send` / `dispatch`) are explicitly user-initiated from a composer or command.
- **II. Privacy by Default**: Zero Mosaico chatter or signing keys enter Loro sync; daemon communication is strictly local Unix socket IPC.
- **III. Clear App Ownership**: Spiti+ owns only the generic host contracts (`054-plugin-architecture`); `plugins/mosaico/` owns Mosaico integration.
- **IV. Reliable & Reversible Changes**: Disabling `mosaico` in Group Settings immediately removes all Mosaico UI/mounts with zero leftover state.
- **V. Verification on Real Workflows**: Verified with deterministic mock Unix-socket server tests in Rust + `UIHostingController` hierarchy tests in Swift + live validation against real `~/.mosaico/daemon.sock` in `Personal`.
