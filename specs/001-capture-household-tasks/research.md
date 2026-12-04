# Design research: Capture household tasks

## Runtime and app boundary

**Decision** — Run one TypeScript service under Node.js 24 LTS on Kind2. Pin `@earendil-works/pi-agent-core` and `@earendil-works/pi-ai` to `1.8.0` and commit the npm lockfile during implementation. Use built-in `fetch`, `node:sqlite`, and `node:test`. Give the app its own directory, configuration, and staging state.

**Rationale** — The package metadata returned Node `>=22.19.0`, and Node 24 provides `DatabaseSync`. One process can own the authenticated webhook and serialize edits. The repo has no existing app runtime to extend. The current Mac ran a SQLite smoke check on its installed Node 26.7.0. Validate the planned Node 24 runtime in implementation. [Pi Agent package](https://www.npmjs.com/package/@earendil-works/pi-agent-core/v/1.8.0) · [Node 24 SQLite reference](https://nodejs.org/download/release/latest-v24.x/docs/api/sqlite.html)

**Alternatives considered** — A separate Telegram service and Pi CLI subprocess would add deployment and process boundaries. The existing tgplex bridge is useful precedent. Its mention mode still supplies ordinary messages as Pi context, which exceeds this pilot's intake boundary. [tgplex delivery rules](https://github.com/pablof7z/pi/blob/1ed92ec2173b8b1234aeac6c261e9222c5a16c51/tgplex/src/shared/delivery.ts#L13-L23)

## Telegram transport and interaction

**Decision** — Register `https://household-bot.f7z.io/telegram/webhook` for the supplied `@transparent_agent_bot`. Telegram authenticates requests via the webhook secret header. Accept one named staging topic and role-specific Telegram user IDs. Confirm each Telegram update after processing it. Preserve message identity and proposal IDs across redelivery.

**Rationale** — The owner approved this identity receiving messages for Household Mgmt and Household Mgmt Staging. Route filtering at the app boundary discards production, General, other topics, and ordinary chat before agent access or storage. The existing Kind2 Caddy and systemd services provide public TLS and supervision. One-time enrollment learns the actual topic ID from the designated owner's Telegram command, verifies the staging title through the Bot API, and starts paused. [Telegram setWebhook](https://core.telegram.org/bots/api#setwebhook) · [Telegram messages](https://core.telegram.org/bots/api#message)

## Pi proposal and data disclosure

**Decision** — Embed Pi's core `Agent` with a fresh empty message history, fixed system prompt, `tools: []`, and one explicitly configured provider/model through Pi AI. Route every request to that provider and model, use its dedicated credential, and specify a bounded request timeout without fallback. A model call only receives current capture text after it matches an operator-approved fixture fingerprint. Use synthetic fixtures by default.

**Rationale** — Pi Agent Core supplies the agent loop without loading Pi's coding-session resources or injecting a working directory. The app supplies only the approved task text and fixed instruction. Its local Markdown reader checks for duplicates, while the model gets no file contents or chat history. Accept final assistant text only from a successfully completed turn, parse the closed JSON shape, and validate it before rendering. Credential access and authorization to disclose content are separate checks. [Pi Agent SDK](https://github.com/earendil-works/pi/blob/v1.8.0/packages/agent/README.md) · [Pi provider configuration](https://github.com/earendil-works/pi/blob/v1.8.0/packages/ai/README.md) · [Pi response types](https://github.com/earendil-works/pi/blob/v1.8.0/packages/ai/src/types.ts)

**Alternatives considered** — Pi's coding-session SDK could use a custom empty resource loader and a tool-free session but would still add a coding-session context layer. An agent-side write tool would add capabilities to a workflow that only needs structured suggestions. [Pi full-control SDK example](https://github.com/earendil-works/pi/blob/v1.8.0/packages/coding-agent/examples/sdk/12-full-control.ts)

## Durable edits, replay, and operator recovery

**Decision** — Keep Markdown authoritative and SQLite for proposal state, pause state, replay, and write intent. Serialize actions in one worker. Under the pilot's cooperative write rule, the worker is the sole writer while active and operators pause before opening and saving manual edits. Capture the file revision with the preview, recheck it before replacement, write a synced sibling temporary file, replace the target atomically, and sync its directory. Persist the write intent before replacement and include a unique operation marker in the same Markdown addition.

**Rationale** — SQLite transactions can protect workflow state. A synced replacement gives a whole-file transition on the tested local filesystem, and a marker plus revision digests lets startup classify a crash between file replacement and SQLite commit. A revision check followed by rename has a race with editors that ignore the pause rule. The pilot uses a dedicated unsynced local staging directory and requires cooperative manual editing. After a restart, resolve any interrupted write before an operator manually edits the file. The Mac smoke check confirmed same-directory rename, file sync, and directory sync with the installed Node runtime. [Node filesystem reference](https://nodejs.org/download/release/latest-v24.x/docs/api/fs.html) · [SQLite transaction durability](https://www.sqlite.org/atomiccommit.html)

**Alternatives considered** — Using SQLite as the task store would split authority from the human-editable file. Direct append still leaves a partial-write/recovery case and can land on a superseded inode. An atomic rename cannot independently compare the expected revision. Delivering Telegram replies in the same transaction is unavailable. Track reply delivery separately and use an explicit status lookup after an ambiguous send.

## Activation inputs

The Kind2 service supplies the shared bot credential and approved local Ollama model. The first owner command binds the staging chat, named topic, and role IDs. The pilot uses a dedicated state directory and three preapproved synthetic fixture fingerprints. Verify staging identity and visibility, provider authorization, fixture correctness, and the manual baseline before judging the pilot. These are deployment inputs and validation results. The design has defaults for routing, interaction, ownership, retention, and recovery.
