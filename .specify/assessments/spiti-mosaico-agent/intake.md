# Idea Intake: Integrate Spiti+ with Mosaico for the Agent Part

- **Slug**: spiti-mosaico-agent
- **Created**: 2026-12-12
- **Source**: pasted text
- **Type**: exploration

## Idea (as captured)

> I'm thinking about just integrating spiti with mosaico for the agent part

## Restated

Instead of building and operating a separate standalone agent runtime/orchestration layer inside Spiti+, integrate Spiti+ with Mosaico to handle the agent side of household note collaboration.

## Origin & Context

- **Raised by**: Pablo
- **Trigger**: Ongoing design/implementation of the Spiti+ shared household agent (Spec 019) while Mosaico already exists as Pablo's multi-agent fabric and orchestration layer. [NEEDS CLARIFICATION: Whether a specific pain point in Spec 019 or recent Mosaico capabilities triggered this reconsideration now.]

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Which parts of "the agent part" does Pablo want Mosaico to own — agent dispatch/runtime, transport/relay, channel/conversation threading, session lifecycle, or tool/workspace access?]
- [NEEDS CLARIFICATION: How would non-technical household members (e.g., partner on iPhone) interact with a Mosaico-backed agent without needing Mosaico accounts, Tailscale/relay setup, or developer tooling?]
- [NEEDS CLARIFICATION: How does Spiti+'s Nostr/NIP-29 + CRDT/Markdown workspace model map to Mosaico's relay/channel/host/workspace model (both use Nostr relays, or different relays/ACLs)?]
- [NEEDS CLARIFICATION: What happens to multi-household isolation, privacy boundaries, and offline/on-device UX if Spiti+ depends on Mosaico?]
- [NEEDS CLARIFICATION: How much of Spec 019 (`019-shared-household-agent`) or `022-spiti-group-cli` is already built and running today?]
