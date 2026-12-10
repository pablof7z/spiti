# Decision: Shared Household Agent (Telegram & Spiti+ App)

- **Slug**: shared-household-agent
- **Decided**: 2026-12-09
- **Verdict**: go
- **Artifacts reviewed**: `intake.md`, `research.md`, `problem.md`, `concept.md` (updated 2026-12-09), Pablo's 2026-12-09 decisions, and `.specify/memory/constitution.md`

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Eliminates manual copy-paste between standalone AI tools and Spiti+, retires the fragmented isolated Telegram `tasks.md`, and gives every household member direct multi-session research and live document editing from both Telegram and Spiti+. (`problem.md`, `research.md`) |
| Evidence strength | adequate | Live `kind2` capacity, `notes-kind2` peer sync, `LoroEphemeralStore` presence/cursor support, Loro `Changes` attribution/undo, `opensidian edit` CLI precedent, and Pablo's explicit product/policy calls are all directly verified. (`research.md`, `concept.md`) |
| Value vs. inaction | strong | Unifies Telegram and Spiti+ onto one document source of truth and turns Spiti+ into a live human+agent collaborative workspace. (`problem.md`, `concept.md`) |
| Feasibility / appetite | adequate | Option B fits a 3–4 week medium appetite. `kind2` has spare CPU/RAM/disk, `notes-peer` already supports live presence/cursors and `Changes` diffs, and `opensidian edit` gives a proven safe-merge CLI blueprint. Requires deploying production `spiti.service`, the authenticated streaming server, and the `spiti edit` CLI. (`concept.md`, `research.md`) |
| Strategic fit | strong | Aligns with Spiti+'s real-time collaborative Markdown architecture, resolves Constitution Principle III (single source of truth in Spiti+ docs), satisfies Principle II via explicit owner authorization of `kind2` Pi sessions, and strengthens Principle IV via `spiti edit` safe merges, `lock: true` enforcement, and session-level `Changes` attribution/undo. (`constitution.md`, `concept.md`) |
| Risk posture | adequate | Key risks are explicitly bounded: `spiti edit` enforces `lock: true` and `.household.json` protection plus conflict-safe merges, every edit is reversible in `Changes` with agent+session attribution, and access is gated to enrolled household members / authorized Telegram actors. Operational hardening of the streaming endpoint and concurrent-edit conflict handling will be verified in spec/plan/tests. (`concept.md`, `constitution.md`) |

## Verdict & Rationale

**Verdict: `go` — hand off to `$speckit-specify` for Option B (Dedicated Streaming Agent Service on `kind2` + Multi-Session Spiti+ Agent Tab + Unified Telegram + Live `spiti edit` CLI).**

Pablo's four decisions resolved every blocker from the initial assessment: (1) build both Telegram and the Spiti+ Agent tab together over a dedicated streaming server on `kind2`; (2) back each conversation with a real operator-configured Pi session on `kind2` with unrestricted workspace reads; (3) allow direct edits to unlocked notes via a safe-merge `spiti edit` CLI with live presence, cursor, typing updates, and agent+session attribution in `Changes`; and (4) retire the isolated Telegram `tasks.md` store completely while giving each member a multi-session list mapping 1-to-1 to Pi sessions. All scorecard criteria are now `adequate` or `strong`.

## If go — Handoff to `$speckit-specify`

- **Problem**: Household members need to delegate research and multi-document edits from both Telegram and Spiti+ against the real shared workspace, without juggling disconnected AI tools or an isolated Telegram `tasks.md` file.
- **Chosen approach**: Option B — Dedicated authenticated streaming agent service on `kind2` managing 1-to-1 Pi sessions, exposed to a new multi-session **Agent** tab in Spiti+ (iOS + macOS/iPadOS) and a unified **Telegram** bridge (retiring isolated `tasks.md`), paired with a **`spiti edit` CLI** (modeled on `opensidian edit`) that safely edits unlocked Spiti+ notes with live collaborator presence, cursor, incremental typing updates, and agent+session attribution in `Changes`.
- **In scope**:
  - Dedicated streaming agent service on `kind2` managing per-member/per-conversation Pi sessions (configured on `kind2` by operator, full read access to workspace).
  - Spiti+ **Agent** tab (compact iPhone 4th tab + Mac/iPad sidebar destination) showing the member's session list, new-session creation, live streaming chat with tool/document progress links, stop/cancel, and clean offline/error states — scoped to the active household group (Spec 018).
  - Unified Telegram access for authorized household members (text + voice notes transcribed on `kind2`) routed to Pi sessions writing directly to Spiti+ docs, retiring isolated `/var/lib/household-telegram/tasks.md`.
  - `spiti edit` CLI (and companion read/list workspace interface if needed) for safe conflict-aware editing of unlocked Spiti+ Markdown docs with `lock: true` and `.household.json` write rejection, live collaborator presence/cursor/typing broadcast, and agent + session attribution in `Changes` with one-tap undo.
  - Production `spiti.service` peer enrollment on `kind2` as prerequisite for live workspace access.
- **Out of scope**:
  - Passive monitoring or unsolicited replies in ordinary household Telegram chat.
  - Editing `lock: true` notes or `.household.json` membership/keys by the agent.
  - In-app model/provider/tool configuration UI (controlled directly via Pi configuration on `kind2`).
  - Public or non-household multi-tenant access.
- **Success metrics**:
  - Any authorized household member can start and resume independent Pi sessions from the Spiti+ Agent tab (with live streaming replies) or Telegram, seeing changes land in real Spiti+ docs with zero isolated `tasks.md` writes.
  - While the agent edits an unlocked note via `spiti edit`, another member viewing that note sees the agent's live presence, cursor, and incremental edits in real time, and `Changes` attributes the edit to the agent + session with clean one-tap restore.
  - 100% of blocked writes (`lock: true` notes, `.household.json`, unauthorized actors) are rejected without corrupting workspace state, and concurrent human edits are preserved without silent overwrite.
- **Carried-forward open questions**:
  - Should sessions started in Telegram appear in the member's Spiti+ Agent tab session list (and vice versa), and can a member optionally view or join another household member's session? *(Default in spec: sessions are owned by the initiating member and unified across Telegram + Spiti+ for that member, with clear labeling.)*
  - How should a user choose between starting a new session vs. continuing an existing session in Telegram (e.g., replying to a bot message continues that session; a fresh DM/command or `/new` starts a new session)? *(Default in spec: reply-to-message continues that session; `/new` or fresh invocation starts a new session.)*
