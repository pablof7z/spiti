# Decision: Integrate Spiti+ with Mosaico for the Agent Part

- **Slug**: spiti-mosaico-agent
- **Decided**: 2026-12-12
- **Verdict**: needs-clarification
- **Artifacts reviewed**: `intake.md`, `research.md`, `problem.md`, `concept.md`, `.specify/memory/constitution.md`, `specs/019-shared-household-agent/tasks.md`, and `/Users/pablofernandez/Work/mosaico` architecture docs

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | adequate | Eliminating duplicate agent runtime management and connecting household work to Pablo's broader Mosaico society is real, though Spec 019's standalone runtime is already 48/50 tasks built. (`problem.md`, `research.md`) |
| Evidence strength | strong | Directly verified from both codebases: Spec 019 (`~5,017 LOC`, 48/50 tasks complete) and Mosaico (`README.md`, `fabric-architecture.md`, `daemon-rpc-messaging.md`, commit `e535c8d6`). (`research.md`) |
| Value vs. inaction | adequate | Connecting Spiti+ to Mosaico adds cross-project reach and shared `@mention` semantics, but full replacement before Spec 019 cutover carries high rework cost for modest near-term gain. (`problem.md`, `concept.md`) |
| Feasibility / appetite | adequate | Option A fits a `small` (days) appetite and Option B fits a `medium` (1–2 weeks) appetite; Option C is `large` and collides with Mosaico's own architectural boundaries. (`concept.md`) |
| Strategic fit | adequate | High alignment on agent society & Opensidian `@mention` convergence, but direct relay replacement conflicts with Household Constitution Principle II (privacy) and Mosaico's public-read single-relay / 600-char non-streaming design. (`research.md`, `constitution.md`) |
| Risk posture | adequate | Risks are well-understood (privacy leakage on public-read dev relay, loss of SSE streaming, 600-char message cap, churn on finished Spec 019 work) and cleanly bounded by Option A or an isolated Option B gateway. (`concept.md`) |

## Verdict & Rationale

**Verdict: `needs-clarification` — pause before rewriting Spec 019; confirm Pablo's priority between Option A (ship Spec 019 + Mosaico peer bridge) and Option B (thin Spiti+ gateway backed by isolated Mosaico sessions).**

All technical facts are verified, and the assessment rules out a raw/direct Mosaico replacement (Option C) because Mosaico's public-read single-relay profile, 600-character message cap, lack of token-by-token streaming, and lack of `.household.json` Ed25519 auth + Telegram voice conflict with Spiti+'s household UX and privacy requirements. However, both **Option A** (keep `apps/household-agent`, finish the last 2 tasks of Spec 019, and wire opt-in Mosaico peer access) and **Option B** (keep Spiti+'s auth/Telegram/`spiti edit` gateway, swap `pi-manager.ts` for isolated Mosaico sessions) are viable with distinct trade-offs. Choosing between them depends on Pablo's product call on streaming UX, privacy isolation, and whether removing `pi-manager.ts` is worth pausing Spec 019's imminent rollout.

## If needs-clarification

- **Blocking questions**:
  - [NEEDS CLARIFICATION: Is the main goal (A) shipping Spec 019 this week and letting it call into Mosaico as a peer, or (B) replacing `apps/household-agent`'s Pi subprocess pool with Mosaico sessions before cutover?]
  - [NEEDS CLARIFICATION: Is live token-by-token streaming in Spiti+ iOS still required, or are discrete turn-level replies acceptable?]
  - [NEEDS CLARIFICATION: Must household conversations stay strictly off Pablo's public-read dev Mosaico relay (local-only or dedicated isolated Mosaico instance), or is a channel on the existing fabric acceptable?]
- **Revisit stage**: shape (or directly to `decide` → `go` once Pablo picks Option A or Option B)
