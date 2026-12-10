# Concept: Shared Household Agent (Telegram & Spiti+ App)

- **Slug**: shared-household-agent
- **Created**: 2026-12-08
- **Updated**: 2026-12-09 (updated with Pablo's decisions)
- **Recommended option**: Option B — Dedicated Streaming Agent Service on `kind2` + Multi-Session Spiti+ Agent Tab + Unified Telegram Bridge + Live `spiti edit` CLI

## Options

### Option A — Loro-Native Shared Agent (Synced Turns Over Iroh)
- **Sketch**: Enroll a dedicated `Agent` peer on `kind2` synced to the Spiti+ Markdown workspace alongside Pi sessions, exchanging chat turns through synced Loro/Markdown records over Iroh with no HTTP API.
- **Appetite**: `medium` (2–3 weeks)
- **Trade-offs**: Zero new HTTP server or auth surface and offline prompt queuing, but lacks live token-by-token streaming and interactive stop/progress UX in the app.
- **Rabbit holes**: Synced chat conflict handling and expressing live streaming/tool progress over CRDT documents.

### Option B — Dedicated Streaming Agent Service + Multi-Session App Tab + Unified Telegram + Live `spiti edit` CLI *(Selected by Owner)*
- **Sketch**: Run a streaming agent service on `kind2` that manages real, individually addressable **Pi sessions** (using `kind2`'s operator-configured Pi setup with unrestricted read access to the household workspace). Expose it over an authenticated HTTPS/WebSocket endpoint for a new **Agent** tab in Spiti+ (iPhone tab bar + Mac/iPad sidebar) AND connect **Telegram** to the same service — retiring the isolated Telegram `tasks.md` store so Spiti+ docs are the sole source of truth for all household notes and tasks. Each conversation maps 1-to-1 to a Pi session; members see a list of their sessions in the Agent tab, can create new sessions, and can resume any session across app and Telegram with live streaming responses. For editing documents, package a **`spiti edit` CLI** (modeled on `opensidian edit`) that edits unlocked Spiti+ notes safely through the live `kind2` peer, enforces `lock: true` and `.household.json` protection, attributes every change to the agent **and its specific session** in `Changes`, and broadcasts live collaborator presence, cursor/caret position, and incremental typing updates into the document in real time.
- **Appetite**: `medium` (3–4 weeks)
- **Trade-offs**: Wins on native ChatGPT/Claude-like streaming UX, true multi-session Pi management, unified Spiti+ document truth across Telegram and App, and real-time collaborative presence/cursor/attribution when the agent edits notes. Requires building and hardening an authenticated streaming endpoint on `kind2`, enrolling production `spiti.service`, and delivering the live `spiti edit` CLI + peer attribution extensions.
- **Rabbit holes**: Device authentication/revocation synced with `.household.json`; preserving safe concurrent merges while streaming live typing/cursor updates through Loro; clean multi-group scoping (Spec 018) so sessions never cross household group boundaries; smooth cutover from `household-telegram.service`'s old `tasks.md` without losing voice-note transcription.

### Option C — Phased Rollout (Telegram First, Then App Agent Tab)
- **Sketch**: Ship production `spiti.service` + Pi agent via Telegram first (~1 week), then add the Spiti+ Agent tab in a second milestone (~2 weeks).
- **Appetite**: `small` + `medium` (~3 weeks total)
- **Trade-offs**: Faster initial Telegram feedback, but delays the in-app multi-session Agent tab Pablo wants as part of the core experience.
- **Rabbit holes**: Reworking Telegram-first session storage when adding the streaming App tab later.

## Recommendation

**Selected: Option B — Dedicated Streaming Agent Service + Multi-Session Spiti+ Agent Tab + Unified Telegram + Live `spiti edit` CLI**, per Pablo's explicit decisions on 2026-12-09:
1. Build both **Telegram** and the **Spiti+ Agent tab** together backed by a dedicated streaming server on `kind2`.
2. Back each conversation with a real **Pi session** running on `kind2`, configured directly by Pablo on `kind2` with no artificial read-access restrictions.
3. Let the agent edit unlocked Spiti+ notes directly through a **`spiti edit` CLI** (inspired by `opensidian edit`) that merges safely, blocks `lock: true` notes and membership tampering, attributes every edit to **the agent + its session**, and broadcasts live presence, cursor, and typing updates as it edits.
4. Retire the isolated Telegram `tasks.md` store completely so Spiti+ documents are the sole source of truth, and give each member a clear multi-session list in the **Agent** tab mapping 1-to-1 to Pi sessions.

## Out of Scope

- Passive monitoring or unsolicited replies in ordinary household Telegram chat (explicit invocation/DM/reply or configured Brain dump rules only).
- Modifying `lock: true` notes or `.household.json` membership/keys via the agent.
- App-side model/tool policy UI (model, provider, and tool configuration stay in Pi's configuration on `kind2`).
- Multi-tenant or public non-household users.

## Assumptions to Validate

- Production `spiti.service` will be enrolled on `kind2` for the active household group(s) so `kind2` holds a live peer synced with household phones and Macs.
- Device authentication to the `kind2` streaming agent service can reuse each device's enrolled Iroh/Spiti+ identity (verifying membership against `.household.json`) with zero extra passwords.
- Loro commit metadata (`meta.message`) and `LoroEphemeralStore` presence can carry agent + session attribution and live cursor/typing updates cleanly into Spiti+'s existing collaborator UI and `Changes` view.
- Existing `household-telegram` voice transcription (`whisper.cpp` on `kind2`) can be preserved as an input front-end to the unified Pi agent service.
