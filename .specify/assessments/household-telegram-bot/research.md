# Idea Research: Household Telegram bot

- **Slug**: household-telegram-bot
- **Created**: 2026-12-04
- **Evidence confidence (overall)**: medium. Pablo's requests and the prior repository establish concrete work the bot might support. Current household demand, sustained benefit, and behavior in the named groups remain unmeasured.

## Users & Demand

- **Stated demand.** Pablo asked for a Pi-backed bot that monitors a Telegram group and its topics and can update Markdown. In Family Hub he previously asked to track routines and exceptions, maintain useful contact records, and let either adult own and reorder Markdown-backed tasks. These are requests from one household member. [S1, S3, S4] (cited, high)
- **Observed work.** Family Hub has committed Markdown for todos, calendars, and house projects. Pablo also reviewed the assistant's contact edits and asked it to update the related indexes and clarify vague entries. The files and follow-up show real recordkeeping work. Frequency and time saved are unknown. [S2, S3] (cited, high)

## Prior Art

- **Transparent and Chores.** Pablo asked Transparent to send a message to Chores and the assistant reported a successful delivery. The supplied DigDig session identifies a separate Family Hub project with richer household workflows. The records reviewed leave open whether the same bot account handled those workflows or edited Markdown in response to a Chores message. [S2, S5] (cited, medium)
- **Family Hub.** Its written rules used Telegram topics for conversation and the repo for durable records. The todo guide documents retaining task context, checking duplicates, and offering help with reminders, research, drafts, or calculations. The Telegram guide calls for silence during ordinary family conversation, with exceptions for direct requests, mentions, and reports on work in progress. These are historical rules. [S2] (cited, high)
- **Pi and Telegram.** The archived tgplex test reports a live Pi model turn from a DM-shaped input and accepted Telegram replies. A separate Chief test reports creating and binding a forum topic. The local tgplex checkout contains topic routing and send support. The archive does not demonstrate a household Markdown edit initiated in a Telegram topic. [S6] (cited, medium)

## Market & Context

- Family Hub already had a narrower path for shared tasks. Pablo commissioned a web todo UI backed by the Markdown files and requested editing, assignment, filtering, and drag reordering. Continued use of that app is unknown. [S2, S4] (cited, high)
- Two public projects document narrower bot workflows. Family Task Organizer combines a Telegram bot, AI-assisted task capture, and reminders. Domovoy records chore completions in Notion and posts a daily reminder. Their READMEs describe capabilities. Household adoption, reliability, and time savings are unknown. [S7] (cited, medium)

## Data & Constraints

- Telegram message fields distinguish topics with `is_topic_message` and `message_thread_id`, and outgoing messages accept a thread ID. Published Bot API client references describe group admin visibility and explain why polling cannot be used while a webhook is set and how offsets confirm updates. The reported admin roles for Household Mgmt and Household Mgmt Staging still need live verification. [S1, S8] (cited, medium)
- Pi exposes programmatic sessions and configurable tool access. Its CLI documents shell and file-write tools in the default selection. The data sent to the model and the actions available to it depend on the enabled tools and session inputs. [S9] (cited, high)
- The reviewed material contains no measurements for current group activity, missed tasks, manual effort, or model usage. [S1–S6] (cited, high for the reviewed material)

## Evidence Against the Idea

- Markdown edits can create work when related records fall out of sync. Pablo had to ask for both contact entries and their indexes to be updated and for vague descriptions to be corrected. [S3] (cited, high)
- Receiving ordinary group messages creates more opportunities to interrupt than the historical etiquette called for. The scope of monitoring and the threshold for speaking or acting are separate household decisions. [S2, S8] (cited, medium)
- Chores previously had a scheduled school-message monitor that the assistant reported deleting. The record establishes that the automation ended. The reason and its value while running are unknown. [S10] (cited, medium)
- If the recurring need is primarily task capture or reminders, the existing Markdown workflow or a narrower Telegram bot may cover it with fewer decisions about agent access and intervention. Whether those cover this household's current need is unknown. [S2, S4, S7] (assumption, low)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Which recent household tasks, handoffs, or updates would have benefited, and how are they handled today? What would count as an improvement?]
- [NEEDS CLARIFICATION: Which existing notes should carry forward, and what is one valuable Markdown edit with a clear correct outcome?]
- [NEEDS CLARIFICATION: Which people and topics may trigger actions? Should ordinary conversation provide context, and when should the bot speak or ask for approval?]
- [NEEDS CLARIFICATION: What household content may be retained or sent to a model provider, and what should be deleted or kept private?]
- [NEEDS CLARIFICATION: Which events actually arrive in staging, including ordinary messages and General versus named topics?]

## Sources

- **S1** — [Household Telegram bot intake](intake.md), Pablo's current request and reported Telegram group setup. Local repository.
- **S2** — Family Hub checkout `~/Work/family-hub-f7z`, commit `e5d048b`, root `AGENTS.md` lines 3–10 and 38–67, `todos/AGENTS.md` lines 3–5 and 39–62, `calendar/AGENTS.md` lines 3–16 and 39–53, `house/AGENTS.md` lines 3–10, and tracked files. Local repository.
- **S3** — DigDig `27864/transcript` locations 0, 13, 23, 32, “Routine Documentation Updates.”
- **S4** — DigDig `20042/transcript` locations 0, 127, 135, 152, “Minimalist Todo List App.”
- **S5** — Supplied DigDig `01a24085-e35a-7d11-9b84-f185c81b3db7/transcript` location 471; underlying Chores test at `20600/transcript` locations 4–6.
- **S6** — DigDig `4655/transcript` location 1937 and `2886/transcript` location 942, plus `~/Work/pi` commit `1ed92ec` under `tgplex/src/gateway`, especially `surface-resolve.ts` and `telegram-client.ts`.
- **S7** — [Family Task Organizer](https://github.com/mansimane/family-task-organizer) and [Domovoy](https://github.com/xaved88/domovoy) repository READMEs (host `github.com`, policy `allowlisted`).
- **S8** — [Telegram message model](https://github.com/go-telegram/bot/blob/main/models/message.go), [send parameters](https://github.com/go-telegram/bot/blob/main/methods_params.go), [Bot API client update reference](https://github.com/TelegramBots/Telegram.Bot/blob/master/src/Telegram.Bot/TelegramBotClientExtensions.ApiMethods.cs), and [community mirror of the Telegram Bot FAQ](https://github.com/dinhomathias/Amc/blob/master/Frequently-Asked-Questions.md) (host `github.com`, policy `allowlisted`).
- **S9** — Upstream [Pi SDK](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/sdk.md) and [Pi CLI tool documentation](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/cli.md) (host `github.com`, policy `allowlisted`).
- **S10** — DigDig `20319/transcript` locations 0, 12, 16, 18–19, “Viber Monitoring Automation.”
