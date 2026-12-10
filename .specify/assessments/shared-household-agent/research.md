# Idea Research: Shared Household Agent (Telegram & Spiti+ App)

- **Slug**: shared-household-agent
- **Created**: 2026-12-08
- **Evidence confidence (overall)**: medium — technical infrastructure, Spiti+ sync architecture, prior household-bot work, and constitutional constraints are verified directly from source and live `kind2` inspection (`high`); household-member demand beyond Pablo, actual research/edit frequency, and authorized privacy/autonomy boundaries remain unverified (`low`).

## Users & Demand

- **Stated demand from Pablo.** Pablo explicitly requested an always-on agent (likely a Pi session) running on `kind2`, reachable by any household member via both Telegram and a new **Agent** tab in Spiti+, with access to all household data to delegate research and manipulate workspace documents. — [source: S1 `intake.md`] (cited, high)
- **Prior household recordkeeping demand.** Earlier research for `household-telegram-bot` documented recurring household work across todos, calendars, house projects, and `/crm/` contacts, including prior Family Hub guidance explicitly calling for assistant help with "research, drafts, or calculations" alongside Markdown edits. — [source: S2 `.specify/assessments/household-telegram-bot/research.md`] (cited, high)
- **Other household members' demand is unmeasured.** While `kind2` has an existing `marina` user account and Spiti+ is built for multi-member household collaboration, no direct signal from Marina (or other household members) is recorded regarding whether they prefer Telegram, an in-app Agent tab, or both, or what edit autonomy they trust. — [source: S3 `kind2/host.md`; S2] (cited for absence / ASSUMPTION for preference, low)
- **No baseline metrics exist** for current household research delegation effort, manual Markdown updates, or adoption of the newly deployed `household-telegram` voice/Brain dump capture flows. — [source: S2; S4 `kind2/household-telegram.md`] (cited, high)

## Prior Art

- **Existing narrow Telegram bot on `kind2` (`apps/household-telegram`).** `@transparent_agent_bot` already runs live on `kind2` (`household-telegram.service`, behind `https://household-bot.f7z.io/telegram/webhook`) serving **Household Mgmt** and **Brain dump** via Node 24, `@earendil-works/pi-agent-core` `1.8.0`, local Whisper (`whisper.cpp` Base), and local Ollama (`qwen2.5:1.5b`). However, it is strictly a single-turn, zero-tool (`tools: []`) JSON task extractor writing only to an isolated `/var/lib/household-telegram/tasks.md` file — it has **no** session memory, **no** web search, and **no** access to the Spiti+ workspace. — [source: S4; S5 `apps/household-telegram/src/propose.ts`, `task-store.ts`, `capture.ts`] (cited, high)
- **Spiti+ always-on peer (`notes-kind2` / `apps/backend`).** Spiti+ already has a Rust peer binary (`notes-kind2 serve STATE MARKDOWN`) that joins a phone-created Spiti+ group via Loro Protocol over Iroh, projects the workspace to plain Markdown files on disk, and reconciles external file edits back into Loro every 2 seconds. — [source: S6 `apps/backend/src/main.rs`, `workspace_peer.rs`; S7 `specs/007-peer-workspace-sync/spec.md`, `specs/008-phone-created-groups/spec.md`] (cited, high)
- **Built-in author attribution and non-destructive undo (`Changes`).** Commits `6719c26` and `518382b` shipped Loro `peer_id`-to-member attribution and an in-app `Changes` sheet showing unified line diffs per version with one-tap non-destructive restore (`Restore This Version`). If an agent edits via its own enrolled peer identity, Spiti+ natively attributes and lets household members inspect and revert its edits. — [source: S8 `apps/ios/DESIGN.md`; git log `6719c26`, `518382b`] (cited, high)
- **Prior Pi + web + Telegram integrations.** Pablo's `kind2` host previously ran `@agegr/pi-web` at `pi.f7z.io` (protected by Caddy Basic Auth), and the local `~/Work/pi/tgplex` repo implements Telegram-to-Pi routing with topic support. — [source: S3 `kind2/network.md`; S2] (cited, medium)
- **Previous Family Hub Markdown agent.** Family Hub documented a Markdown-backed household assistant with rules for silence in ordinary chat, duplicate checks, and research/drafts. A prior Viber/school monitoring automation was later deleted, showing that noisy or high-maintenance household automations get turned off. — [source: S2] (cited, medium)

## Market & Context

- **Current workaround.** Today, a household member who wants to research a topic (e.g., contractors, travel, gear, household projects) and record structured findings in Spiti+ must use a separate chat app (ChatGPT/Claude/Perplexity/local Pi), manually copy/format results into Spiti+ Markdown, and coordinate follow-ups in Telegram. Meanwhile, tasks captured by `@transparent_agent_bot` land in `/var/lib/household-telegram/tasks.md` rather than in Spiti+. — [source: S4; S5] (cited for current system; ASSUMPTION for external chat tools, medium)
- **Spiti+ navigation context.** Compact iPhone navigation was recently simplified (Spec 015, Dec 7) to 3 top-level destinations: `Home`, `Contacts`, and trailing `Search` (`Tab(role: .search)`). Spec 016 (Calendar, Dec 8) intentionally kept iPhone at 3 tabs while expanding the Mac/iPad sidebar to `Home`, `Calendar`, `Todos`, `Contacts`, `Search`. Adding an **Agent** tab brings compact iPhone to 4 tabs — within iOS HIG's 3–5 tab guideline. — [source: S8 `apps/ios/DESIGN.md`; S9 `specs/015-unified-home-and-embedded-widgets/spec.md`, `specs/016-calendar-view/spec.md`] (cited, high)

## Data & Constraints

- **Live `kind2` host capacity and current deployment state.** `kind2` is Debian 12 x86_64 with Intel Core Ultra 7 265 (20 logical CPUs), 62 GiB RAM, and ~470 GiB free disk (after the 2026-12-07 Bitcoin stack retirement). Currently running: `household-notes-staging.service` (`notes-kind2 serve /var/lib/household-notes-staging/peer /var/lib/household-notes-staging/markdown`), `household-telegram.service`, `ollama.service`, and `caddy.service`. **Critical gap**: production `spiti.service` is **not** active on `kind2` yet (`/var/lib/spiti` does not exist; `SPITI-RELEASE.md` notes the live host has not yet been migrated), and the `pi` CLI binary is not globally installed (`pi not found`). — [source: S3 `kind2/host.md`; S10 live SSH check on `kind2`, 2026-12-08; S11 `SPITI-RELEASE.md`] (cited, high)
- **Available models on `kind2`.** `ollama list` on `kind2` currently has local `qwen2.5:1.5b` and `nomic-embed-text`, plus cloud-routed models (`glm-5.2:cloud`, `minimax-m3:cloud`, `qwen3-coder-next:cloud`, `deepseek-v4-pro:cloud`, `deepseek-v4-flash:cloud`, `gpt-oss:120b-cloud`). Real web research and reliable multi-file Markdown editing exceed what local `1.5b` models can handle and therefore require a capable cloud model (or larger external API provider). — [source: S10; ASSUMPTION on 1.5b capability, high]
- **Spiti+ has no HTTP backend or device auth layer.** Spiti+ iOS/macOS communicates solely via Loro Protocol over Iroh using device Iroh keypairs listed in `.household.json`. `notes.f7z.io` serves only static invite pages and Apple Universal Links metadata. Adding an interactive **Agent** tab therefore requires either (a) communicating through synced Loro/Markdown rooms over Iroh, or (b) introducing a new authenticated HTTPS/WebSocket endpoint on `kind2`. — [source: S6; S7; S12 `apps/backend/deploy/notes.f7z.io.caddy`] (cited, high)
- **Lock and membership protection gap on disk.** `notes-kind2`'s `reconcile_external` reconciles arbitrary on-disk changes to Markdown files and `.household.json` back into Loro without checking `lock: true` YAML frontmatter (which is currently enforced only in the Spiti+ UI). An unrestricted filesystem agent on `kind2` could modify locked notes or tamper with `.household.json` unless constrained at the tool/workspace boundary. — [source: S6 `apps/backend/src/workspace_peer.rs`; S8] (cited, high)
- **Household Constitution (v1.1.0) hard requirements.**
  - *Principle I (Household Control)*: Must define who can trigger it, what it may read/change, where it may respond, which actions require confirmation, stay quiet on ordinary chat, and provide a household pause control.
  - *Principle II (Privacy by Default)*: Must use minimum data needed, document what is sent to external services/model providers, and obtain workflow-specific authorization before disclosing household data to external providers.
  - *Principle IV (Reliable and Reversible Changes)*: Automated writes must be limited to authorized records, validated, preserve concurrent work, and leave enough trace for correction/reversal.
  - *Data Boundaries*: Enforce permitted paths at the tool boundary; keep credentials out of agent context. — [source: S13 `.specify/memory/constitution.md`] (cited, high)

## Evidence Against the Idea

- **High blast radius from combining full data access, web research, and write tools.** Giving one agent read access to all household notes + `/crm/` contacts, unrestricted web browsing/search (untrusted external content), and file-write permissions creates a classic indirect prompt-injection vector: a malicious or crafted webpage fetched during research could instruct the agent to alter notes or leak private household information via outbound web queries. — [source: S13; standard agent-security model / ASSUMPTION] (high)
- **Direct tension with Household Constitution Principle II (Privacy by Default).** Passing "all the data" to a cloud LLM for general-purpose research and editing conflicts with "minimum household data needed" unless the household explicitly authorizes full-workspace cloud model disclosure (or scopes/excludes sensitive files) or amends the rule. — [source: S13] (cited, high)
- **History of index/format drift from agent Markdown edits.** Prior Family Hub logs show Pablo had to correct assistant-made Markdown edits when related indexes fell out of sync or entries were vague. Spiti+ relies on clean YAML frontmatter (`date`, `due`, `date-range`, `lock`, `pinned`), `[[todo:...]]` / `[[calendar:...]]` links, Option A companion folders, and fenced widgets — careless agent edits could break formatting or collide with live mobile edits. — [source: S2; S8; S9] (cited, high)
- **Two-channel + two-bot fragmentation risk.** `household-telegram.service` is already live in **Household Mgmt** and **Brain dump** writing to `/var/lib/household-telegram/tasks.md`. Adding a second Telegram bot or keeping two disconnected task/doc stores will confuse household members unless their relationship is explicitly unified or bounded. — [source: S4; S5] (cited, high)
- **Real engineering cost of a second transport for the App tab.** Spiti+ is currently a clean offline-first P2P app with zero HTTP API. Building a separate streaming chat backend + auth + push notifications + offline queue could balloon scope relative to starting with a simpler synced or Telegram-first flow. — [source: S6; S7; S12] (cited, high)
- **Production Spiti+ peer prerequisite.** `spiti.service` is not yet live on `kind2` with the real household workspace; until `kind2` runs an enrolled production peer, no server-side agent has access to live Spiti+ docs. — [source: S10; S11] (cited, high)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Which external cloud model provider(s) and web-search tools are authorized to see the household Spiti+ workspace, and are any notes/folders (e.g., `/crm/`, locked notes, specific private folders) off-limits?]
- [NEEDS CLARIFICATION: Should the agent write directly to unlocked Markdown docs (relying on Spiti+ `Changes` diffs and one-tap restore), or require explicit confirmation before modifying/deleting files?]
- [NEEDS CLARIFICATION: Should Telegram and the Spiti+ Agent tab share one continuous household thread, support multiple task/topic threads, or separate per-member sessions?]
- [NEEDS CLARIFICATION: Should this agent supersede/absorb the existing `household-telegram` bot (`@transparent_agent_bot`) and retire isolated `tasks.md`, or operate as a separate bot/trigger?]
- [NEEDS CLARIFICATION: Is production `spiti.service` ready to be enrolled on `kind2` as an always-on peer for the real household workspace?]
- [NEEDS CLARIFICATION: How does Marina (and any other household member) want to interact with the agent — Telegram, the Spiti+ app, voice notes — and what guardrails matter to them?]

## Sources

- **S1** — [Shared household agent intake](intake.md) (local repository).
- **S2** — [Prior household Telegram bot research](../household-telegram-bot/research.md) (local repository).
- **S3** — Kind2 infrastructure documentation: `/Users/pablofernandez/src/infrastructure/machines/157.180.102.242-kind2/{host.md,network.md,services.md}` (local infrastructure repository).
- **S4** — Kind2 household Telegram runbook: `/Users/pablofernandez/src/infrastructure/machines/157.180.102.242-kind2/household-telegram.md` (local infrastructure repository).
- **S5** — Existing bot implementation: `apps/household-telegram/src/{propose.ts,task-store.ts,capture.ts,config.ts,webhook.ts}` and `apps/household-telegram/package.json` (local repository).
- **S6** — Always-on peer backend: `apps/backend/src/{main.rs,workspace_peer.rs}` and `apps/backend/deploy/spiti.service` (local repository).
- **S7** — Sync & membership specs: `specs/007-peer-workspace-sync/spec.md` and `specs/008-phone-created-groups/spec.md` (local repository).
- **S8** — Native UI & `Changes` attribution guide: `apps/ios/DESIGN.md` and git commits `6719c26`, `518382b` (local repository).
- **S9** — Recent navigation specs: `specs/015-unified-home-and-embedded-widgets/spec.md` and `specs/016-calendar-view/spec.md` (local repository).
- **S10** — Live read-only SSH inspection of `kind2` on 2026-12-08 (`systemctl`, `/opt`, `/var/lib`, `ollama list`, `which pi`).
- **S11** — `SPITI-RELEASE.md` (local repository).
- **S12** — `apps/backend/deploy/notes.f7z.io.caddy` (local repository).
- **S13** — `.specify/memory/constitution.md` (Household Apps Constitution v1.1.0, local repository).
