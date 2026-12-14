# Problem Definition: Integrating Spiti+ with Mosaico for Agent Capabilities

- **Slug**: spiti-mosaico-agent
- **Created**: 2026-12-12
- **Inputs used**: intake.md | research.md

## Problem Statement

Operating a standalone agent runtime and session lifecycle inside Spiti+ duplicates the agent management, multi-harness dispatch, and cross-project coordination Pablo already maintains in Mosaico, while isolating the household agent from the rest of Pablo's agent society. However, household members on iPhone and Telegram still need zero-setup household authentication, private conversations, responsive live interaction, and safe collaborative document editing that a developer coordination fabric alone does not provide.

## Affected Users & Stakeholders

- **Users**: Pablo (operator and household member) — bears the maintenance burden of running two separate agent runtimes and loses cross-project continuity between household work and his wider agent society.
- **Users**: Other household members (iPhone/iPad/Telegram) — need fast, private, zero-configuration agent help and live collaborative note edits without touching developer tools, keys, or relay setup.
- **Stakeholders**: Pablo (owner of both Spiti+ and Mosaico) — decides where the architectural boundary sits between household product ownership and shared agent infrastructure.

## Goals

- Eliminate unnecessary duplication of agent session lifecycle, harness management, and cross-project coordination between Spiti+ and Mosaico.
- Preserve Spiti+'s household-grade experience: zero extra passwords/accounts for enrolled household devices, private household conversations (Constitution Principle II), responsive live feedback, Telegram voice access, and safe live collaborative document editing (`lock: true` enforcement, conflict-safe merges, `Changes` undo).
- Allow household agent work to participate in or benefit from Pablo's broader agent ecosystem where explicitly desired, without leaking private household content onto public-read developer channels.
- Protect near-term delivery momentum given that Spec 019 is already 48/50 tasks implemented.

## Non-Goals

- Forcing non-technical household members to install Mosaico, manage Nostr keys, or learn channel/harness syntax.
- Replacing Spiti+'s collaborative Markdown editing layer (`spiti edit`, Loro live presence/cursor, `Changes` attribution/undo), which is Spiti+-specific.
- Turning Mosaico's developer coordination fabric into a consumer chat server or weakening Mosaico's own minimal boundaries.
- Breaking offline-first note, calendar, todo, or contact editing in Spiti+.

## Success Metrics

- **Operational simplicity**: Number of independent agent runtime/session pools Pablo must configure and maintain on `kind2` (baseline: 1 bespoke `apps/household-agent` pool built in Spec 019, plus Mosaico elsewhere).
- **Household UX parity (qualitative + measurable)**: Enrolled household members can start/resume agent conversations from Spiti+ and Telegram with zero extra setup, see live collaborative edits and `Changes` undo in notes, and experience no privacy regression (baseline: Spec 019 acceptance criteria).
- **Privacy boundary compliance**: 0 private household conversation bodies or note contents exposed on public-read relays without explicit household authorization (baseline: 0).
- **Time to usable household agent**: Days to live household use on `kind2` (baseline: Spec 019 has 2 rollout tasks left — `T049` drill and `T050` cutover).

## Cost of Inaction

If Spiti+ ships and keeps `apps/household-agent` completely disconnected from Mosaico, Pablo maintains a second custom Pi subprocess manager (`pi-manager.ts`) alongside Mosaico, stays locked to a single Pi RPC runtime for household tasks, and cannot coordinate household agent sessions with his broader Mosaico agents or reuse the same session model across Opensidian and Spiti+. Conversely, rushing an un-bounded replacement before clarifying the boundary would stall Spec 019's nearly-complete rollout and risk breaking privacy and mobile UX.

## Open Questions

- [NEEDS CLARIFICATION: Which problem matters most to Pablo right now — (1) removing bespoke Pi session management on `kind2`, (2) giving the household agent cross-project reach into Mosaico agents, or (3) unifying `@agent` / `@mention` across Spiti+ and Opensidian?]
- [NEEDS CLARIFICATION: Is real-time token-by-token streaming in Spiti+ iOS still required, or is turn-level / discrete-message delivery acceptable if it simplifies the backend?]
- [NEEDS CLARIFICATION: Must household agent traffic stay strictly off Pablo's public-read dev Mosaico relay (e.g., isolated instance or local-only bridge), or is a channel on the existing fabric acceptable?]
- [NEEDS CLARIFICATION: Does `kind2` already run a Mosaico daemon, or would Mosaico need to be deployed there first?]
