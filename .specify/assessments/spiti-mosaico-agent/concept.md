# Concept: Integrate Spiti+ with Mosaico for the Agent Part

- **Slug**: spiti-mosaico-agent
- **Created**: 2026-12-12
- **Recommended option**: Option A — Ship Spec 019 + Mosaico Peer Bridge (with Option B as the clean runtime-consolidation alternative if Pablo prefers dropping `pi-manager.ts` before cutover)

## Options

### Option A — Ship Spec 019 + Opt-In Mosaico Peer Bridge
- **Sketch**: Complete the final two rollout tasks of Spec 019 (`T049` live drill and `T050` `kind2` cutover) so Spiti+ gets its live streaming Agent tab, zero-setup Ed25519 household auth, Telegram voice bridge, and `spiti edit` live cursors right away. Give the household Pi sessions on `kind2` explicit, opt-in access to Mosaico (so they can consult or hand off tasks to `#infrastructure`, `#work-organizer`, or other Mosaico agents when relevant) while keeping raw household transcripts and notes off the public-read Mosaico relay.
- **Appetite**: small (days)
- **Trade-offs**:
  - *Wins*: Preserves all 48/50 completed Spec 019 tasks; keeps `<2s` token-by-token SSE streaming, Telegram voice STT, instant `.household.json` revocation, and Constitution Principle II privacy boundaries intact; unlocks cross-project Mosaico collaboration immediately.
  - *Sacrifices*: Keeps `apps/household-agent` (`pi-manager.ts`, 624 LOC) running on `kind2` alongside Mosaico and keeps household sessions bound to Pi RPC rather than arbitrary Mosaico harnesses.
- **Rabbit holes**: Letting household Pi sessions accidentally post private family details into public-read dev channels on the shared Mosaico relay; drifting Pi configurations between `kind2` and Mosaico.

### Option B — Thin Spiti+ Gateway Backed by Mosaico Sessions
- **Sketch**: Keep Spiti+'s household-specific layers (`spiti edit` + `live_edit.rs`, native iOS/macOS Agent UI, Ed25519 `.household.json` auth, and Telegram/Whisper voice), but replace `pi-manager.ts` inside `apps/household-agent` with Mosaico session dispatch and signed `mosaico session send` (matching Opensidian's `@mention` model). An isolated household Mosaico daemon on `kind2` owns harness selection (Pi, Codex, AGY, etc.), session lifecycle, and crash recovery, while the thin Spiti+ gateway enforces household auth, privacy isolation, and app/Telegram delivery.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**:
  - *Wins*: Eliminates bespoke Pi subprocess management; lets household agents run on any Mosaico-supported harness; unifies Spiti+ (including upcoming in-note `@agent` callouts) with Opensidian's Mosaico session model.
  - *Sacrifices*: Loses token-by-token SSE streaming unless Mosaico adds a streaming channel; runs into Mosaico's 600-character `channel_send` limit for longer household replies; delays live household use while re-plumbing an already-tested Spec 019 backend.
- **Rabbit holes**: Lifting or working around Mosaico's 600-char message cap and discrete-turn delivery; setting up and maintaining a second isolated Mosaico instance/relay on `kind2` for household privacy; re-verifying iOS/Telegram streaming UX.

### Option C — Direct Mosaico-Native Client (Eliminate `apps/household-agent`)
- **Sketch**: Remove `apps/household-agent` entirely. Have Spiti+ iOS/macOS talk directly to a private household Mosaico relay/MCP endpoint (mapping household members to Nostr identities), use Mosaico channels/sessions as the conversation store, and let Mosaico agents edit notes via `spiti edit` on `kind2`. Handle Telegram separately or via a minimal standalone webhook into Mosaico.
- **Appetite**: large (weeks to months)
- **Trade-offs**:
  - *Wins*: Zero custom household agent backend; single protocol and session model across Spiti+, Opensidian, and Mosaico.
  - *Sacrifices*: Discards ~3,880 LOC of finished Spec 019 server/client code; breaks zero-setup iPhone household auth unless a new key-provisioning/relay-auth layer is built; loses live SSE streaming and unified Telegram voice; pushes consumer-chat and relay-auth (NIP-42) complexity into Mosaico against Mosaico's own stated boundaries.
- **Rabbit holes**: Introducing NIP-42 or private relay auth into Mosaico (explicitly flagged in `mosaico/docs/fabric-architecture.md` as a major product decision); managing Nostr keys for non-technical household members on iPhone; rebuilding offline cache and multi-household group isolation.

## Recommendation

**Recommend Option A now** (finish Spec 019's last 2 rollout tasks and bridge the household agent to Mosaico as an opt-in peer), and revisit **Option B** only if maintaining `pi-manager.ts` on `kind2` becomes a real operational drag or when building in-note `@agent` callouts.

This satisfies the core goals — getting a private, streaming, zero-setup household agent live in days while connecting it to Pablo's Mosaico society — without throwing away 48/50 completed tasks or colliding with Mosaico's 600-character non-streaming, public-read relay constraints.

## Out of Scope (for the recommended option)

- Replacing `spiti edit`, `notes-kind2` live cursors/presence, or `Changes` session attribution/undo (all Spiti+-specific regardless of option).
- Adding token streaming, NIP-42 relay auth, or mobile chat features to Mosaico core.
- Exposing raw household transcripts or note bodies on Pablo's shared public-read dev Mosaico relay.

## Assumptions to Validate

- Pablo still values token-by-token live streaming and immediate household rollout over eliminating `pi-manager.ts` before cutover.
- Household privacy (Constitution Principle II) remains a hard requirement, meaning household chat cannot simply live on a public-read dev relay without isolation.
- `kind2` can either host an isolated Mosaico client/daemon or invoke `mosaico` safely for opt-in cross-project handoffs.
