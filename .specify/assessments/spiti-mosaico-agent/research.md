# Idea Research: Integrate Spiti+ with Mosaico for the Agent Part

- **Slug**: spiti-mosaico-agent
- **Created**: 2026-12-12
- **Evidence confidence (overall)**: high

## Users & Demand

- **Primary users**: Pablo and household members using Spiti+ on iPhone, iPad, Mac, and Telegram to ask an agent for research and live collaborative edits on household notes — [source: `specs/019-shared-household-agent/spec.md`, `.specify/assessments/shared-household-agent/decision.md`] (confidence: high)
- **Operator demand (Pablo)**: Pablo already runs Mosaico across his coding/ops projects (`#household`, `#infrastructure`, `#work-organizer`, `#mosaico`, `#opensidian`) and recently extended Mosaico (`e535c8d6`, 2026-12-09) with signed `mosaico session send <handle> --nsec ...` to support in-document `@mention` in Opensidian — [source: `/Users/pablofernandez/Work/mosaico` commit `e535c8d6`, `~/Sync/Questions/projects/mosaico/README.md`] (confidence: high)
- **Non-technical household UX requirement**: Household members on iPhone cannot be expected to manage Nostr `nsec` keys, run a local Mosaico daemon, or learn developer channel syntax; Spiti+ requires zero extra accounts/passwords and enrolled-device household auth — [source: `specs/019-shared-household-agent/plan.md`, `.specify/memory/constitution.md`] (confidence: high)

## Prior Art

- **Spec 019 (`019-shared-household-agent`) is already 48/50 tasks implemented (~5,017 LOC)** across three layers, with only the disposable live drill (`T049`) and production `kind2` cutover (`T050`) remaining — [source: `specs/019-shared-household-agent/tasks.md`, repo `wc -l`] (confidence: high):
  - **Rust workspace editing layer** (`apps/backend/src/control_socket.rs`, `live_edit.rs`, `bin/spiti.rs`; ~1,130 LOC): `spiti list|read|edit` CLI over Unix socket to `notes-kind2`, enforcing `lock: true` and `.household.json` write protection, 3-way merge, live Loro presence/cursor/incremental typing, and `Changes` session attribution/undo. Real `spiti edit` sync was verified on 2026-12-11 (`1896599`).
  - **Spiti+ iOS/macOS Agent tab** (`apps/ios/Spiti/Agent*.swift`; ~1,604 LOC): native `.insetGrouped` session list, streaming SSE chat view, tappable note-link chips, Ed25519 household-key auth, per-group isolation, and offline cache.
  - **Bespoke Node/TS agent daemon** (`apps/household-agent/src/*.ts`; ~2,283 LOC): custom `pi --mode rpc` subprocess pool (`pi-manager.ts`, 624 LOC), SQLite session/event store (`store.ts`, 402 LOC), HTTPS + SSE streaming API (`api.ts`, 393 LOC), Ed25519 auth (`auth.ts`, 126 LOC), and Telegram webhook + Whisper STT (`telegram.ts`, `transcribe.ts`, 367 LOC).
- **Planned follow-up (`inline-agent-and-mention-picker`)**: Plans in-note `@agent` callouts in Spiti+ with one session per note, margin status dots, and quiet streaming — closely mirroring Opensidian's Mosaico `@mention` plugin — [source: `~/Sync/Questions/projects/spiti/plans/inline-agent-and-mention-picker.md`] (confidence: high)
- **Mosaico's own architecture & boundaries**:
  - Mosaico is a NIP-29 Nostr coordination fabric (one relay, public reads, NIP-29 signed-event writes, no NIP-42 connection auth) with a local Rust daemon managing detached PTY supervisors, durable session resume, inbox/claims, and cross-host `@mention` delivery — [source: `/Users/pablofernandez/Work/mosaico/README.md`, `docs/fabric-architecture.md`, `docs/daemon-design.md`] (confidence: high)
  - Mosaico explicitly documents what it is *not*: "Not an orchestrator," "Not an agent, and not an agent host," and "Not a dashboard" — [source: `/Users/pablofernandez/Work/mosaico/README.md`] (confidence: high)
  - Mosaico's `channel_send` caps authored messages at **600 characters** and delivers discrete `kind:9` events rather than token-by-token streaming or structured tool-progress SSE — [source: `/Users/pablofernandez/Work/mosaico/docs/daemon-rpc-messaging.md`] (confidence: high)
  - Mosaico supports `mosaico mcp --http --oauth` for hosted chatbots (ChatGPT/Grok) and `mosaico session send --nsec` for signed external injection, plus isolated multi-instance daemons — [source: `~/.gemini/config/skills/mosaico/references/mcp-chatbot-setup.md`, commit `e535c8d6`] (confidence: high)

## Market & Context

- **Cost of running two separate agent runtimes (doing nothing)**: Operating `apps/household-agent` on `kind2` alongside Mosaico means maintaining a second bespoke Pi subprocess manager (`pi-manager.ts`), a second session registry, and a siloed household agent that cannot natively reach Pablo's other Mosaico agents (e.g., `#infrastructure`, `#work-organizer`) or be observed/steered from Mosaico/Opensidian — [source: `apps/household-agent/src/pi-manager.ts`, `/Users/pablofernandez/Work/mosaico/README.md`] (confidence: high)
- **Sunk vs. reusable work in Spec 019**: Even if Mosaico replaces the agent runtime/session layer, **~2,734 LOC of Spec 019 are Spiti+-specific and still required**: `spiti edit` + `live_edit.rs` + `control_socket.rs` (Loro CRDT safe merge, live cursor/presence, `lock: true`, `Changes` undo) and the native iOS/macOS Agent UI + Telegram voice STT bridge — [source: `specs/019-shared-household-agent/plan.md`] (confidence: high)

## Data & Constraints

- **Privacy & Constitution Principle II**: Household Constitution requires privacy by default and strict authorization before exposing household data. Mosaico's current fabric profile uses **public reads on one relay with no NIP-42 AUTH** (`docs/fabric-architecture.md`). Putting private household notes/chat onto Pablo's shared dev Mosaico relay would expose household chat to every dev agent and any relay reader unless isolated onto a private/dedicated Mosaico instance or kept off-relay — [source: `.specify/memory/constitution.md`, `/Users/pablofernandez/Work/mosaico/docs/fabric-architecture.md`] (confidence: high)
- **Multi-household isolation (Spec 018) & instant revocation**: Spiti+ authenticates devices via enrolled Iroh Ed25519 keys verified live against `.household.json` so unlinking a device revokes access immediately. Mosaico uses Nostr pubkeys + NIP-29 group rosters — [source: `specs/019-shared-household-agent/plan.md`, `/Users/pablofernandez/Work/mosaico/docs/fabric-architecture.md`] (confidence: high)
- **Interactive mobile UX**: Spec 019 requires `<2s` token-by-token streaming, live note-link chips, interactive **Stop**, and offline cache in Spiti+ iOS/macOS. Mosaico's NIP-29 `kind:9` transport has a 600-character message limit and no token-level streaming protocol — [source: `specs/019-shared-household-agent/plan.md`, `/Users/pablofernandez/Work/mosaico/docs/daemon-rpc-messaging.md`] (confidence: high)
- **Host topology**: `kind2` is the always-on Debian server running `spiti.service` (`notes-kind2`). Whether `kind2` already runs a `mosaico daemon` or would need one installed/configured is not verified in local repo files — ASSUMPTION (confidence: low)

## Evidence Against the Idea

- **Direct full replacement breaks core Spec 019 UX and privacy guarantees**: Replacing `apps/household-agent` outright with raw Mosaico NIP-29 channels would lose token-by-token SSE streaming, hit Mosaico's 600-char `kind:9` message cap, lack native iOS Ed25519 `.household.json` auth and Telegram/Whisper voice STT, and conflict with Mosaico's public-read single-relay model under Household Constitution Principle II — [source: `/Users/pablofernandez/Work/mosaico/docs/fabric-architecture.md`, `docs/daemon-rpc-messaging.md`, `.specify/memory/constitution.md`]
- **High near-term churn on nearly shipped work**: 48/50 tasks of Spec 019 are already written and tested locally; throwing away `apps/household-agent` before even running `T049`/`T050` risks weeks of rework to recreate streaming, Telegram voice, and household auth on top of Mosaico — [source: `specs/019-shared-household-agent/tasks.md`]
- **Mosaico is deliberately a coordination fabric, not a consumer chat backend**: Stretching Mosaico to become a streaming mobile chat server or household auth gateway contradicts Mosaico's own stated boundaries ("Not an agent host", "Not a dashboard", "one product, one relay selection") — [source: `/Users/pablofernandez/Work/mosaico/README.md`, `docs/fabric-architecture.md`]

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Is Pablo's main motivation (a) avoiding maintaining a custom Pi runtime/daemon on `kind2`, (b) letting household agents tap into his wider Mosaico agent society (`#infrastructure`, `#work-organizer`, Opensidian), or (c) using the same `@mention` UX across Opensidian and Spiti+?]
- [NEEDS CLARIFICATION: Is Pablo comfortable with a thin household-owned gateway on `kind2` (for iPhone auth, SSE streaming, Telegram voice, and privacy boundary) that delegates agent execution/coordination to Mosaico, OR does he want Spiti+ iOS to speak directly to Mosaico's relay/daemon?]
- [NEEDS CLARIFICATION: Should household conversations stay strictly isolated from Pablo's dev Mosaico relay (separate Mosaico instance or private bridge), or is a dedicated channel on the existing fabric acceptable?]
- [NEEDS CLARIFICATION: Does `kind2` already run `mosaico daemon`, or would deploying Mosaico on `kind2` be new operational setup?]

## Sources

- Local repo: `specs/019-shared-household-agent/plan.md`, `tasks.md`, `.specify/assessments/shared-household-agent/decision.md`
- Local repo: `.specify/memory/constitution.md`
- Local repo: `/Users/pablofernandez/Work/mosaico/README.md`, `docs/fabric-architecture.md`, `docs/daemon-design.md`, `docs/daemon-rpc-messaging.md`, `docs/daemon-rpc-channels.md`, commit `e535c8d6`
- Local vault: `~/Sync/Questions/projects/spiti/README.md`, `plans/shared-household-agent-spec.md`, `plans/inline-agent-and-mention-picker.md`, `~/Sync/Questions/projects/mosaico/README.md`
