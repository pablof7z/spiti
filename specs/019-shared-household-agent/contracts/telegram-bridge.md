# Contract: Unified Telegram Bridge (`apps/household-agent`)

**Feature**: `019-shared-household-agent`  
**Supersedes**: `specs/001-capture-household-tasks/contracts/telegram-pilot.md` (retires isolated `/var/lib/household-telegram/tasks.md`)

---

## 1. Webhook & Authorization

- **Endpoint**: `POST https://household-bot.f7z.io/telegram/webhook` (Caddy proxies to `apps/household-agent`).
- **Authentication**: Constant-time verification of `X-Telegram-Bot-Api-Secret-Token` against configured webhook secret; reject invalid secrets with `401`.
- **Actor & Chat Filtering (before media download or Pi invocation)**:
  - Require human sender (`from.is_bot === false`, `sender_chat === undefined`).
  - Look up `from.id` in `telegramUsers` mapping (`telegram_user_id -> { member_id, group_id, is_operator }`). Unknown senders are dropped silently (`204 No Content`).
  - Allowed chats:
    1. **Direct Messages (`chat.type === "private"`)** from a mapped household member — all text and voice messages accepted.
    2. **Configured Household Group (`Household Mgmt`)** — ordinary conversation stays completely silent; accepted ONLY when the message explicitly invokes/mentions `@<botUsername>`, uses a bot command (`/ask`, `/new`, `/stop`, `/pause`, `/resume`, `/status`), or replies directly to a prior bot message.
    3. **Configured Brain Dump Group (`Brain dump`)** — plain text and voice notes from mapped household members are accepted and routed directly to the member's Brain dump / household Pi session to update real Spiti+ documents.
  - Any message from an unconfigured group or unmapped user is dropped immediately before downloading voice audio or spawning Pi.

---

## 2. Multi-Session Routing Rules

- **Reply to an agent message**: Looks up `(chat_id, reply_to_message.message_id)` in `telegram_routes` and continues that exact Pi session.
- **`/new [prompt]` or fresh explicit invocation** (DM with `/new`, new `@<botUsername>` mention not replying to a bot message): Creates a new persistent Pi session owned by `member_id` in `group_id` and records the outgoing reply message ID in `telegram_routes`.
- **DM without `/new`**: Continues the member's most recent active DM session (or creates one if none exists); `/new` starts a clean session anytime.
- **Cross-Surface Visibility**: Every Telegram-created session is stored in the same `sessions` table under `owner_member_id` with `source_channels` containing `"telegram"`, so it immediately appears in and can be continued from the member's Spiti+ **Agent** tab.

---

## 3. Voice Note Processing

1. Download Telegram voice audio only after chat + sender authorization and pause check succeed (enforce max duration limit).
2. Transcribe locally on `kind2` via `ffmpeg` + `whisper.cpp` Base model (`/opt/household-telegram/whisper`).
3. Always delete temporary audio and transcript files in a `finally` block (including on error).
4. Pass the transcript to the target Pi session with voice provenance note; edits to household docs happen exclusively via `spiti edit`.

---

## 4. Document Truth & Legacy Retirement

- **Zero writes to `/var/lib/household-telegram/tasks.md`**. All tasks, research summaries, and updates go directly into the synced Spiti+ Markdown workspace via `spiti edit` with `SPITI_SESSION_ID` and `SPITI_SESSION_TITLE`.
- Replies in Telegram summarize the result and list the Spiti+ document paths created or updated (e.g., `Updated projects/house.md`).
- When paused (`/pause` by an operator), Telegram replies with a brief paused notice on explicit commands/DMs (and stays silent on ordinary group chat), starting zero Pi turns.

---

## 5. Operator & Member Commands

- `/new [prompt]` — start a new Pi session.
- `/stop` — abort the currently running turn in the replied-to (or active) session.
- `/status` — report active/paused state and group connection health (no message contents).
- `/pause` / `/resume` — operator-only commands pausing or resuming agent turns across both Telegram and the Spiti+ App API for the group.
