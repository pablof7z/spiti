# Transparent Telegram intake

Telegram posts to `household-bot.f7z.io/telegram/webhook`. Caddy sends the
authenticated POST to `telegram-inbox.service` on Kind2. The service commits
eligible messages to SQLite before acknowledging them. The Spiti Household
Agent LaunchAgent on the Mac connects to `/telegram/inbox/wake` over WebSocket
and fetches pending work through the authenticated HTTPS inbox. It also checks
the inbox when it starts and every 15 minutes. Telegram's Bot API uses HTTPS
webhooks for this setup. The polling and WebSocket both use the same inbox.

Ordinary messages wait for five quiet minutes per chat, topic, and sender.
Mentions, bot commands, and replies to the bot bypass the timer. The worker
records message IDs before running Pi to avoid repeating edits after a retry.
An acknowledged inbox row retains the message ID and clears the message body.
Automatic group capture is silent. Explicit group replies contain confirmed
Spiti note paths or responses to operator commands. Failures are recorded
locally.

Telegram photos are exposed to the worker's agent as turn-scoped IDs. Use
`spiti_workspace` with `action: "attach"`, the todo item path, `photo_id`, and
`alt`. The bridge pipes the image into the same group-scoped command available
to CLI users:

```sh
spiti attach /home/groceries/evaporated-milk photo.jpg --alt "Product label" -g spitimas
```

The command creates a linked note if the checkbox is inline, then saves the
image in the note and syncs its bytes as a workspace asset. The checklist
keeps the checkbox and its link. For an inline item under a named section,
include the section ID, for example `/home/groceries/shopping/evaporated-milk`.
Use the child note path in the CLI receipt for subsequent attachments.

## Live configuration

- Kind2's `/var/lib/household-telegram/inbox.json` holds the worker credential,
  Telegram webhook secret, allowed senders and chats, and inbox SQLite path.
  Keep the file readable only by the service account.
- The Mac's `~/Library/Application Support/Spiti Agent/config.json` holds the
  bot token, inbox credential, allowed chat routes, and the Spitimas member
  binding. The worker uses local ffmpeg and Whisper for Telegram voice notes.
- Telegram rooms verified for Transparent are Household Mgmt, Brain dump, and
  Shopping. For capture-only household members, map the Telegram user ID to
  approved chat IDs in the inbox's `captureUsers` and add a worker user binding
  with the same `captureChatIds` and their Spitimas member ID. This allows group
  capture without DM, operator, or group reply access.
- Configure `groceryTopicIds` to route only the Groceries topic to
  `/home/groceries`. General counts as topic `1`. Other Shopping topics route
  to the relevant household or project note.
- To add a Telegram broadcast channel, verify bot membership and set
  `channelAuthors` in both configs to map that channel ID to an existing
  authorized Telegram user ID. Forum topics inside configured chats use the
  chat ID and keep independent debounce windows.
- The inbox keeps accepting Telegram updates while the Mac worker is offline.
  Only the worker runs Pi or edits Spiti notes.

## Verify and roll back

Check Kind2's `telegram-inbox.service`, the public `/healthz` endpoint,
and the Mac worker's `/healthz` on port 3420. Read the worker log for
`telegram_inbox_websocket_connected`, `telegram_inbox_poll`, and
`telegram_batch_delivered`. Read the agent database when you need the actual
turn outcome. Inbox acknowledgement confirms delivery to the handler.

To revert the route, stop the worker and check the new inbox for pending rows.
Start the retained `household-telegram.service`, restore the Caddy site from
`household-bot.f7z.io.caddy.before-spiti-inbox`, and reload Caddy. Keep both
SQLite databases for recovery. Telegram keeps the same webhook URL and secret.
