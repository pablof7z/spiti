# Feature Specification: Shared Household Agent (Spiti+ Agent Tab, Telegram & Live Document Editing)

**Feature Branch**: `master` (tracked as `019-shared-household-agent`)

**Created**: 2026-12-09

**Status**: Draft

**Input**: [Shared household agent decision handoff](../../.specify/assessments/shared-household-agent/decision.md) (Option B) and Pablo's 2026-12-09 decisions: always-on household agent backed by real Pi sessions on `kind2` (operator-configured with unrestricted workspace read access), reachable via a dedicated streaming service from both a new multi-session **Agent** tab in Spiti+ and unified Telegram access (retiring the isolated Telegram task list completely), with live collaborative editing of unlocked notes through a `spiti edit` interface that shows collaborator presence, cursor, and incremental typing updates and attributes every edit in `Changes` to the agent and its session.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Multi-Session Streaming Agent Tab in Spiti+ (Priority: P1)

As a household member using Spiti+ on iPhone, iPad, or Mac, I want a top-level **Agent** destination that lists my agent sessions for the current household group, lets me start a new session or resume any past session, and streams live replies and activity progress so I can delegate research and document updates directly inside the app without switching tools.

**Why this priority**: The in-app multi-session Agent tab is the primary household entry point inside Spiti+, turning research and document delegation into a native, immediate experience on every household device.

**Independent Test**: Open Spiti+ as an enrolled household member on iPhone and Mac, open the **Agent** tab, start a new session, send a research + note-creation request, observe streaming reply chunks and live activity/document links appear in real time, tap an edited document link to open it, return to **Agent**, start a second independent session, and verify both sessions remain separately resumable with independent conversation histories.

**Acceptance Scenarios**:

1. **Given** an enrolled household member opens Spiti+ on a compact iPhone screen, **When** the workspace loads, **Then** **Agent** appears as a top-level bottom tab alongside **Home**, **Contacts**, and **Search**; on iPad/Mac sidebar layouts, **Agent** appears as a top-level sidebar destination with a dedicated keyboard shortcut.
2. **Given** a member opens the **Agent** tab, **When** the session list loads, **Then** they see their sessions for the active household group ordered by most recent activity (showing each session's title/summary, live status such as running or idle, and timestamp) plus an obvious action to start a new session.
3. **Given** a member starts a new session or opens an existing one and sends a prompt, **When** the agent works on the request, **Then** the reply streams live into the conversation as it is generated, active tool/research/document-edit progress is shown clearly (including tappable references to any notes the agent opens or modifies), and each session maps 1-to-1 to its own persistent backend agent session.
4. **Given** an agent turn is currently running in a session, **When** the member taps **Stop**, **Then** the active turn halts cleanly, any partial response or completed document edits remain intact and visible, and the member can immediately send a follow-up message in that session.
5. **Given** the member's device is offline or the household agent service is temporarily unreachable, **When** they open the **Agent** tab, **Then** previously synced session transcripts remain readable (or a clear status state is shown), sending is cleanly disabled or surfaces an actionable retry error, and normal offline Spiti+ note editing remains completely unaffected.

---

### User Story 2 - Live Collaborative Document Editing via `spiti edit` (Priority: P1)

As a household member collaborating with the agent, I want the agent to edit unlocked Spiti+ documents through a safe `spiti edit` interface so that when I am viewing a document it is working on, I see its collaborator presence, live cursor, and edits appearing incrementally as if another person were typing, while locked notes and membership records stay protected and every edit is attributed to the agent and its session in `Changes`.

**Why this priority**: Real-time collaborative editing with presence, safe conflict merging, lock enforcement, and session-level attribution is what makes delegating document manipulation trustworthy instead of scary or destructive.

**Independent Test**: Open an unlocked household note in Spiti+ while invoking `spiti edit` on that note from an agent session. Observe the agent's collaborator avatar, inline cursor/caret, and incremental text changes appear live in the open editor. Open `[...]` → **Changes** and verify the version shows both the agent and the originating session identity and restores cleanly. Repeat against a `lock: true` note and `.household.json` and confirm both writes are refused with zero modifications.

**Acceptance Scenarios**:

1. **Given** an unlocked note is open on a household member's device and an agent session edits it via `spiti edit`, **When** the edit runs, **Then** the member sees the agent appear in collaborator presence for that note, sees its live cursor/caret move where it is editing, and watches the text changes appear incrementally in real time, with presence clearing promptly once the edit finishes.
2. **Given** an agent session creates or edits an unlocked Markdown note via `spiti edit`, **When** a household member opens that note's **Changes** history, **Then** the edit entry identifies both the agent and the specific session that made it, displays an accurate unified diff, and supports non-destructive one-tap **Restore This Version**.
3. **Given** a household member is editing the same unlocked note concurrently with an agent `spiti edit` call, **When** edits touch different parts of the note, **Then** both edits merge cleanly without losing either party's work; **when** an edit conflicts directly with a fresher human change against the agent's base revision, **Then** existing human work is preserved and `spiti edit` reports a structured per-file conflict so the agent can re-read and retry safely.
4. **Given** a note has `lock: true` in its YAML frontmatter, **When** an agent session attempts to modify or delete it via `spiti edit`, **Then** the edit is rejected with a clear locked-document error and the note remains untouched; the agent may still read locked notes when answering questions.
5. **Given** an agent session attempts to modify group membership metadata (`.household.json`) or a path outside the active workspace Markdown root, **When** `spiti edit` validates the request, **Then** the operation is rejected with zero side effects.

---

### User Story 3 - Unified Telegram Access into Spiti+ Documents (Priority: P1)

As an authorized household member using Telegram, I want to start or continue agent sessions using text or voice notes and have all captured tasks, research notes, and updates written directly into Spiti+ workspace documents—eliminating any separate isolated Telegram task list—so Telegram and the Spiti+ app always operate on the same household knowledge base.

**Why this priority**: Household members rely on Telegram on the go (including voice notes), and keeping a disconnected task file outside Spiti+ breaks the single source of truth for household information.

**Independent Test**: Send a text request and a voice note from an authorized household member in Telegram (both in a direct message or explicit group invocation and in the configured Brain dump group). Verify the voice note is transcribed on the server, the agent updates or creates the relevant Spiti+ Markdown note via `spiti edit`, the change syncs immediately to Spiti+ devices with agent + session attribution, no isolated Telegram `tasks.md` file is written, and ordinary unaddressed conversation in the household group receives no reply.

**Acceptance Scenarios**:

1. **Given** an authorized household member messages the household bot in Telegram (in a direct message or by explicitly invoking/mentioning it in an authorized household group), **When** they ask the agent to research a topic or update/add tasks or notes, **Then** the request runs in a server-side agent session that reads and edits real Spiti+ workspace documents via `spiti edit`, and replies in the originating Telegram chat with the outcome and affected document references.
2. **Given** an authorized household member sends a voice note in an authorized Telegram chat, **When** the bot receives it, **Then** the audio is transcribed on the server, temporary audio/transcript artifacts are cleaned up afterward, and the transcript is routed to the agent session just like text so tasks or research requests land directly in Spiti+ documents.
3. **Given** an authorized household member wants multiple separate conversations from Telegram, **When** they reply to a previous agent message, **Then** it continues that specific session; **when** they start a fresh invocation or issue a new-session command, **Then** a new independent session is created and also appears in that member's Spiti+ **Agent** tab session list.
4. **Given** ordinary conversation occurs in an authorized household Telegram group without addressing the bot (outside explicitly configured capture-only channels), or a message arrives from an unauthorized user or chat, **When** the message arrives, **Then** the bot remains completely silent, starts no agent session, and makes no workspace changes.
5. **Given** the legacy isolated Telegram task file previously existed on the server, **When** the unified agent replaces it, **Then** zero new tasks are written to any isolated Telegram-only task list—all tasks and document updates live exclusively inside the synced Spiti+ workspace.

---

### User Story 4 - Household Access Control, Pause Control & Multi-Group Isolation (Priority: P2)

As a household member belonging to one or more Spiti+ groups, I want agent access restricted strictly to enrolled household members, sessions scoped to the active household group, and a reliable way to pause or recover agent operations so private household spaces stay safe and predictable.

**Why this priority**: Spiti+ supports multiple household groups (Spec 018), and the Household Constitution requires clear authorization, reversible changes, and operator pause control.

**Independent Test**: Switch between two household groups in Spiti+ and confirm the **Agent** tab shows only the active group's sessions (or a clear setup state if that group has no connected agent host). Revoke/unlink a device and verify it can no longer list, open, or message agent sessions. Pause the household agent and confirm new Telegram and app requests are refused cleanly until resumed.

**Acceptance Scenarios**:

1. **Given** a household member belongs to multiple Spiti+ groups, **When** they switch groups in Spiti+, **Then** the **Agent** tab switches to show only sessions belonging to the newly active group, and edits performed by an agent session can touch only that group's workspace.
2. **Given** a device is not enrolled in the household group (or has been unlinked/revoked), **When** it attempts to connect to the agent service, list sessions, or send prompts, **Then** access is denied with zero session or workspace data returned.
3. **Given** an authorized household operator pauses the agent service (via Telegram operator command or server control), **When** any new prompt arrives from Telegram or the Spiti+ app, **Then** no agent turn starts and no workspace edits occur, and the caller receives a clear paused status until resumed.
4. **Given** a member switches away from a session or backgrounds the Spiti+ app while a multi-minute research task is running, **When** they reopen the session later, **Then** the full completed (or still-streaming) transcript and any document edits are present without duplicating the request.

---

### Edge Cases

- **Concurrent human and agent edits on the same line**: If a household member edits the exact lines the agent is trying to change via `spiti edit`, the member's edit is never silently overwritten; `spiti edit` returns a structured per-file conflict detailing the current version so the agent can re-read and merge cleanly.
- **Note locked or deleted mid-research**: If a member locks (`lock: true`) or deletes a note after the agent read it but before `spiti edit` runs, `spiti edit` rejects the write cleanly rather than recreating a deleted note unexpectedly or bypassing the lock.
- **Simultaneous edits across multiple sessions**: If two household members run two different agent sessions that both invoke `spiti edit` on the same note, edits serialize or merge cleanly per file with each session's distinct attribution preserved in `Changes`.
- **Duplicate or retried delivery**: Re-delivered Telegram webhooks or retried app send requests for the same message ID produce a single logical turn rather than duplicating prompts or document edits.
- **Long-running research and connection drops**: If mobile network drops mid-stream, the server-side agent session continues to completion; when the Spiti+ app reconnects, it catches up on missed output seamlessly without restarting the turn.
- **Empty or brand-new session**: Opening a new session in Spiti+ and backing out without sending a message does not pollute the session list with empty untitled rows.
- **Missing or unconfigured agent peer for a group**: If a household group does not have a server-side agent peer configured (or in Mac local-folder-only mode), the **Agent** tab presents a clear, non-intrusive status explaining that no household agent is connected for this workspace, without blocking any note, calendar, todo, or contact features.
- **Privacy in operational diagnostics**: Server and app diagnostic logs record operational status (session ID, request outcome, latency, error class) while omitting prompt bodies, agent replies, private note contents, voice audio, and credentials by default.
- **Accessibility & Dynamic Type**: The **Agent** tab session list, streaming conversation view, composer bar, stop button, and document activity links meet 44×44pt minimum touch targets, preserve WCAG AA contrast in Light and Dark appearances, reflow cleanly at Accessibility-XXXL text sizes without clipping above the keyboard, and expose clear VoiceOver announcements for incoming replies and running/idle state.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001 (Top-Level Agent Entry Point)**: Spiti+ MUST provide a top-level **Agent** destination in the compact iPhone bottom tab bar (alongside **Home**, **Contacts**, and **Search**) and in the iPad/Mac sidebar (with a dedicated keyboard shortcut in the **Go** menu and sidebar navigation history support).
- **FR-002 (Multi-Session Management)**: Each agent conversation MUST map 1-to-1 to a persistent, individually addressable Pi session on the household server. The **Agent** tab MUST list the current member's sessions for the active household group (showing title/summary, active/idle state, and last-updated time), support starting a new session, resuming any existing session, and renaming or archiving/deleting stale sessions without affecting workspace documents.
- **FR-003 (Live Streaming Conversation & Activity Visibility)**: Sending a message in a Spiti+ agent session MUST stream the assistant's response live as it is produced, display live progress indicators while the agent is researching or editing documents, render tappable links to any Spiti+ notes the agent reads or modifies, and provide a **Stop** control to cancel an in-flight turn cleanly.
- **FR-004 (Operator-Controlled Server Agent Runtime)**: Agent sessions MUST run as real Pi sessions on the household server (`kind2`) using the operator's server-side Pi configuration (model, provider, web research, and tools) with unrestricted read access to the active group's synced Spiti+ Markdown workspace and zero artificial app-side read-scope blocks.
- **FR-005 (Safe Workspace Editing CLI — `spiti edit`)**: The system MUST provide a dedicated `spiti edit` command-line interface (modeled on `opensidian edit`'s structured, versioned safe-merge contract) for agent sessions to create, edit, or delete unlocked Spiti+ Markdown documents directly through the live household workspace peer.
- **FR-006 (Live Presence, Cursor & Incremental Typing Display)**: When an agent session edits a document via `spiti edit`, it MUST publish live collaborator presence (identifying the agent/session), move its live cursor/selection across the edited region, and apply text updates incrementally so any household member viewing that note sees the edits arrive live as if a collaborator were typing, clearing presence automatically upon completion or failure.
- **FR-007 (Session-Level Change Attribution & Non-Destructive Undo)**: Every document creation, edit, or deletion performed via `spiti edit` MUST be recorded in Spiti+'s **Changes** history attributed to both the agent identity and the originating session (display name/session reference), displaying an accurate unified diff and supporting non-destructive one-tap **Restore This Version**.
- **FR-008 (Lock, Membership & Conflict Protection)**: `spiti edit` MUST refuse writes or deletions targeting any note with `lock: true` in its YAML frontmatter, refuse any modification to `.household.json` or paths outside the workspace Markdown root, preserve concurrent human edits when merging non-overlapping changes, and return structured per-file conflict responses rather than silently overwriting newer human edits.
- **FR-009 (Unified Spiti+ Document Truth & Telegram Retirement of Isolated Tasks)**: All household tasks, notes, and research outputs triggered via Telegram MUST be written exclusively to synced Spiti+ workspace documents via `spiti edit`. The legacy isolated Telegram-only task list (`tasks.md` outside Spiti+) MUST be retired with zero new writes directed to it.
- **FR-010 (Telegram Multi-Session & Voice Support)**: Authorized household members MUST be able to interact with agent sessions from Telegram via text and voice notes (with server-side transcription and automatic cleanup of temporary audio/transcripts). Replying to an agent message MUST continue that session; starting a fresh invocation or new-session command MUST start a new session. Sessions initiated by a member on Telegram MUST also appear in and be continuable from that member's Spiti+ **Agent** tab session list.
- **FR-011 (Quiet Ordinary Group Chat & Explicit Triggers)**: Ordinary conversation in household Telegram groups MUST trigger no response, no agent turn, and no workspace edit unless the bot is explicitly addressed/invoked or the message arrives in a direct message or an explicitly configured capture group. Messages from unauthorized users or unconfigured chats MUST be dropped before media download or agent execution.
- **FR-012 (Household Authentication & Multi-Group Isolation)**: Only currently enrolled members of a household group (authenticated via their existing enrolled Spiti+ device identity without requiring separate user passwords) and explicitly authorized Telegram household members may access that group's agent service. Revoked/unlinked devices MUST immediately lose access, and sessions MUST remain strictly isolated per household group.
- **FR-013 (Pause, Recovery & Idempotency)**: Authorized household operators MUST be able to pause and resume agent execution across both Telegram and app entry points. Repeated delivery of the same user message (from Telegram retries or network reconnects) MUST produce a single logical agent turn. Reconnecting after a dropped mobile connection MUST resume viewing the ongoing or completed turn without losing output.
- **FR-014 (Offline Resilience & Graceful Unavailability)**: When the device is offline, the agent server is unreachable, or the active workspace has no connected agent peer, Spiti+ MUST surface a clear, non-blocking status message in the **Agent** tab while keeping all local/P2P note, todo, calendar, and contact workflows 100% functional.
- **FR-015 (Diagnostic Privacy)**: Operational logs MUST omit user message bodies, assistant replies, note contents, voice audio, and credentials by default while retaining enough structured operational metadata to diagnose failed turns, blocked writes, and conflicts.
- **FR-016 (Native HIG & Accessibility Compliance)**: All new Spiti+ **Agent** screens, session lists, streaming message views, composers, and presence/attribution indicators MUST follow Apple HIG and pass automated accessibility verification in both Light/Standard and Dark/Accessibility-XXXL on compact iPhone and work cleanly on iPad and Mac Catalyst.

### Key Entities

- **Agent Session**: A persistent 1-to-1 conversation backed by a Pi session on the household server, scoped to one household group and owned by the initiating household member; carries a unique session identifier, human-readable title/summary, status (`idle`, `running`, `error`, `paused`), creation/last-active timestamps, channel origins (Spiti+ app and/or Telegram message mappings), and ordered conversation turns.
- **Agent Turn**: A single user prompt and the agent's streaming response (text chunks, research/tool activity entries, referenced/edited workspace document paths, and terminal status: `completed`, `stopped`, `failed`).
- **Workspace Edit Request (`spiti edit`)**: A structured, versioned edit operation targeting one or more workspace Markdown paths with base revision context, desired changes, and originating agent session metadata; produces per-file applied, locked, invalid-path, or conflict outcomes.
- **Agent Collaborator Presence**: Ephemeral live editing state published while `spiti edit` is actively modifying a note, identifying the agent and session label, active editing flag, and live text cursor/selection range.
- **Attributed Document Change**: A version entry in a note's **Changes** history identifying the agent peer and the specific Agent Session that produced the edit, linked to its unified diff and non-destructive restore point.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001 (Multi-Session Streaming UX)**: An enrolled household member can open the **Agent** tab, start a new session, see the first streamed response tokens appear within 2 seconds of model output starting, switch to a second independent session, and return to the first session with 100% conversation continuity across iPhone and Mac.
- **SC-002 (Live Collaborative Editing Feel)**: When an agent session edits an unlocked note via `spiti edit` while a household member has that note open, the member sees the agent's collaborator presence, live cursor movement, and incremental text edits arrive within 2 seconds on a healthy connection, and presence clears within 10 seconds after the edit finishes.
- **SC-003 (Attribution & One-Tap Undo)**: 100% of agent-authored document edits appear in Spiti+'s **Changes** history identifying both the agent and the originating session, and restoring any prior version succeeds cleanly in one action without losing unrelated note history.
- **SC-004 (Unified Workspace & Zero Legacy Writes)**: 100% of verified Telegram text and voice-note delegations write directly into synced Spiti+ workspace documents (visible on enrolled Spiti+ devices within the normal sync window), with zero writes to any isolated Telegram-only task file and zero replies to unaddressed ordinary group chat.
- **SC-005 (Safety & Conflict Preservation)**: Across verification tests, 100% of unauthorized access attempts, `lock: true` edit attempts, `.household.json` write attempts, and out-of-workspace path attempts are blocked with zero data corruption; 100% of concurrent non-overlapping human+agent edits merge without loss, and 100% of overlapping conflicts preserve human edits cleanly.
- **SC-006 (Accessibility & Native Polish)**: All new **Agent** tab and session screens pass automated accessibility checks with zero unresolved failures in Light/Standard and Dark/Accessibility-XXXL on compact iPhone and operate cleanly across iPad and Mac Catalyst without regressing offline note editing.

## Assumptions

- **Production `kind2` Workspace Peer Prerequisite**: The household's active Spiti+ group(s) will enroll an always-on `kind2` peer (migrating/enabling production `spiti.service`) so the server holds a continuously synced workspace for Pi sessions and `spiti edit`.
- **Single-Member Owned Sessions Unified Across Channels**: Following Pablo's wording ("when I go to the spiti+ agent tab I see a list of my sessions and can talk to any of them"), sessions default to being owned by the initiating household member and unified across that member's Telegram and Spiti+ Agent tab; optional cross-member session sharing can be added later without changing the core session model.
- **Telegram Session Threading Default**: Replying to an agent message in Telegram continues that message's Pi session, while a fresh DM/command or `/new` creates a new session (and the member can also pick up any of their sessions in the Spiti+ Agent tab).
- **Operator-Managed Pi Configuration on `kind2`**: Model selection, API credentials, web research tools, and system skills live in `kind2`'s Pi environment under Pablo's control (explicitly authorized under Household Constitution Principle II); Spiti+ does not expose model/API key settings in the mobile UI.
- **Streaming Typing Speed for Live Edits**: Incremental updates during `spiti edit` should be paced smoothly enough to feel natural and readable as live collaborative typing without adding burdensome latency on large research drafts (e.g., chunked/line-or-sentence bursts rather than slow single-character delays on 2,000-word notes).
- **Multi-Group Readiness (Spec 018)**: Each enrolled household group that connects to `kind2` maintains isolated workspace paths and session registries so switching groups in Spiti+ never mixes sessions or documents.
