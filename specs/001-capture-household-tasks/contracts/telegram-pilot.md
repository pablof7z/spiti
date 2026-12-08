# Telegram and operator contract

## Routing and commands

The HTTPS webhook authenticates Telegram using `X-Telegram-Bot-Api-Secret-Token`. The shared bot may receive updates from both groups. Accept new messages in the configured supergroup with topics disabled. Route by the supergroup ID. Require an actual human sender and numeric role membership. Commands use a leading Telegram `bot_command` entity and the configured bot username. Other chats, edited messages, anonymous `sender_chat`, other bots, and out-of-scope text are ignored. Telegram may deliver some ignored content to the transport. It is discarded before Pi use or storage. Always send to the configured group, with no route fallback.

| Command | Role | Visible outcome in the designated group |
| --- | --- | --- |
| `/setup@<bot>` | Designated owner, or an operator after enrollment | Enrolls the configured group and starts paused. A repeat in that group reports its existing status. |
| `/capture@<bot> <agreed task>` | Request | For approved fixture text, shows one immutable task preview and its opaque reference, or asks the requester to supply a new, complete capture with clearer wording. If the disclosure is unapproved, gives a generic explanation without calling Pi or echoing the text. |
| `/confirm@<bot> <reference>` | Confirm | Applies an eligible, previously displayed proposal once. Returns the confirmed outcome or an actionable fixture-safe failure. Repeating confirmation for an applied reference returns saved status without writing. |
| `/decline@<bot> <reference>` | Confirm | Closes a pending proposal without a write. |
| `/pause@<bot>` | Operate | Acknowledges durable pause and invalidates proposals that have not been applied. The webhook remains available while paused. |
| `/resume@<bot>` | Operate | Enables fresh requests in a new generation once write reconciliation and readiness checks pass. Reject delayed capture commands dated before or at the resume timestamp. |

A tester can hold more than one explicit role. Unauthorized attempts stay silent and cannot advance a proposal. Commands about an invalid or unknown reference return a generic result only to an authorized actor in the configured group. A preview or result uses plain Telegram text. Refer to the opaque proposal reference in the message rather than displaying a local file path or other private metadata.

## Pi proposal boundary

Pi receives one JSON object with `source` and `text`. A `typed_command` body is an approved text capture of at most 160 characters. For authorized voice notes of up to two minutes, the service downloads the media with the Telegram Bot API, runs local Whisper, and sends up to 3,200 transcript characters to local Pi as `telegram_voice_stt`. Pi receives only this body and its source. Temporary media and transcripts are removed after transcription. A voice preview asks the requester to review the transcribed details. The host preserves typed task wording and requires voice summaries and optional details to be present in the transcript. The fixed prompt instructs Pi to return one JSON object. For ordinary voice conversation Pi can return `{"kind":"ignore"}`. Otherwise it returns a proposal or a clarification.

```json
{"kind":"propose","summary":"Refill the guest-room water jug","owner":"Sam","timing":"Friday","context":"Before guests arrive"}
```

```json
{"kind":"clarify","reason":"ambiguous_details"}
```

`propose` requires a single nonempty summary (up to 160 characters). Optional `owner`, `timing`, and `context` are single-line strings with limits of 80, 80, and 240 characters. Omit unknown optional fields. `clarify` accepts only `missing_summary` or `ambiguous_details`, mapped to host-written prompts. Reject unknown keys, invalid shapes, line breaks, task-list markup masquerading as multiple items, and any non-completed model turn. The host escapes fields when rendering and checks local duplicates independently of the model. The adapter can neither read nor apply changes.

## Local operator interface

- `npm run pilot -- --config <path>` starts the loopback HTTP service for the configured private task directory. A missing or mismatched identity, competing local worker, missing task record, or unresolved write uncertainty prevents enabling writes. Caddy terminates TLS and forwards only the health and webhook endpoints.
- `npm run pilot:status -- --config <path>` reads local metadata only: readiness, pause/generation, recent proposal IDs and outcomes, delivery status, and fixed reason codes. Restrict its use to the operator's authorized account and filesystem permissions. No model or Telegram access is required for status.
- `npm run pilot:close-uncertain -- --config <path> --proposal <reference>` closes an unresolved attempt after manual inspection. It requires the worker stopped and the durable pause set. It preserves the receipt, does not touch Markdown, and does not attest that a save succeeded.
- Return a retryable HTTP status on unexpected processing failures and rely on persistent proposal outcomes across Telegram redelivery. An ambiguous outbound timeout records unknown delivery. Preserve the verified write and let an authorized repeat confirmation or local status recover the outcome. Never send a success message before verifying Markdown.
