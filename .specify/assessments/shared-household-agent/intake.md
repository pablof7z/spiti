# Idea Intake: Shared Household Agent (Telegram & Spiti+ App)

- **Slug**: shared-household-agent
- **Created**: 2026-12-08
- **Source**: pasted text (user invocation of `/speckit-assess-intake`)
- **Type**: new-capability

## Idea (as captured)

> I want to run an agent (a pi session probably) that is reachable by any member of the household, it has access to all the data; it will run on the kind2 server.
>
> It will be accessible via both telegram or by a new Agent tab in the app. The idea is that is that it will be possible to delegate researching things to it, that it will be able to manipulate the docs so it can make changes.

## Restated

Run a persistent household AI agent (likely backed by a Pi session) on the `kind2` server with access to all household workspace data, enabling any household member to delegate research tasks and document edits through both Telegram and a new **Agent** tab in the Spiti+ app.

## Origin & Context

- **Raised by**: Pablo
- **Trigger**: [NEEDS CLARIFICATION: Specific recent workflow pain or event prompting expansion beyond the existing single-task Telegram capture bot and manual Spiti+ editing.]

## First-Glance Unknowns

- [NEEDS CLARIFICATION: What counts as "all the data" — the synced Spiti+ Markdown workspace (notes, `/crm/` contacts, attachments), `.household.json`, or additional external/household data sources? Are locked notes (`lock: true`) or any private records excluded?]
- [NEEDS CLARIFICATION: Which model provider and web-research tools are authorized to receive household data, given the Household Constitution's privacy and external-disclosure rules?]
- [NEEDS CLARIFICATION: Should the agent be allowed to edit/create/delete workspace documents directly, or must some or all changes require member confirmation before writing?]
- [NEEDS CLARIFICATION: Should Telegram and the Spiti+ Agent tab share one continuous household session, separate threads/tasks, or per-member private conversations?]
- [NEEDS CLARIFICATION: How does this relate to the existing `household-telegram` bot (`@transparent_agent_bot` serving Household Mgmt and Brain dump into `tasks.md`) — does it replace/unify it or run alongside it?]
- [NEEDS CLARIFICATION: What are the needs and expectations of other household members (e.g., Marina) for interacting with the agent via Telegram vs. the Spiti+ app?]
- [NEEDS CLARIFICATION: How should the Spiti+ iOS/macOS app (currently pure Loro-over-Iroh peer-to-peer with no HTTP API) communicate with the agent running on `kind2`, including when offline or during long-running research?]
