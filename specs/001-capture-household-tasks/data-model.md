# Data model: Capture household tasks

## Pilot configuration and state

| Entity | Fields and invariants |
| --- | --- |
| Configuration | Expected bot user ID and username, one staging supergroup ID and one named topic ID, numeric user ID sets for request/confirm/operate, approved provider/model, approved capture-text SHA-256 fingerprints, and one private staging data directory. Telegram and provider credentials are supplied separately. The record is the fixed `tasks.md` inside that directory. |
| Pilot state | Configuration identity, paused flag, generation counter, earliest accepted message timestamp (reset on resume), last processed update offset, and last update/poll time. A new pilot starts paused. Changing bot, route, record, roles, or model policy requires a paused restart that invalidates pending proposals. Paths outside the staging directory and symlinked record destinations are rejected. |
| Outcome entry | Stable identity based on the configured bot, chat, and Telegram message ID, plus event kind, disposition, timestamp, reason code, and associated proposal ID when present. No raw message bodies, URLs containing credentials, model responses, or record contents. Ignored ordinary events only advance the cursor. |
| Proposal | Opaque display ID, originating request key, pilot generation, author ID, validated task fields while open, preview delivery status, initial record digest, lifecycle state, and optional write intent with pre/post digests and operation ID. One request key creates at most one proposal. Keep terminal metadata as replay evidence during the pilot and remove the candidate content at terminal transition. |
| Markdown task | One unchecked task line with summary, optional owner/timing/context, and an inline HTML comment `<!-- household-task:<proposal-id> -->`. The Markdown line is the task. The ID links it to status and identifies the exact addition for correction. The state database does not serve a separate task list. |

## Validation and state transitions

- Parse only addressed commands from allowed human actors in the configured named topic. Hash the exact capture payload after trimming outer whitespace and check fixture approval before invoking Pi. Preserve the shown proposal independently of any later edits to the source message.
- Validate a bounded, single-task result and render it deterministically as a single safe Markdown line. The agent cannot name a destination or supply a replacement document. Check existing task summaries locally for exact normalized matches and obvious token matches. Ask for a new, distinct capture when a match is ambiguous. A missing, malformed, or unavailable staging record blocks the edit.
- Persist a validated proposal as `awaiting_preview`. Only a positively acknowledged preview can enter `pending`; a failed or ambiguous preview is ineligible for approval. `pending` can become `declined`, `invalidated` by pause, `conflicted` on revision drift, or `applying` after authorized confirmation and durable write intent. Only the matching generation and reviewed proposal are eligible. A pause is recorded in the same serial workflow as confirmation and invalidates every unapplied pending proposal.
- From `applying`, record `applied` only after the synced file change is verified. Record `failed` when it is known no write occurred, `conflicted` for detected drift before replacement, or `uncertain` when evidence is inconclusive. Record Telegram delivery separately as acknowledged, failed, or unknown. A reply failure cannot turn a verified write into a failed write.
- On restart and before any further write, reconcile an interrupted `applying` state by inspecting the live Markdown. If the unique expected marker and digest agree with the intended file, sync the record and directory and record `applied`. If the file is unchanged and the expected marker is absent, mark the interrupted attempt failed and require a fresh request. Other evidence leaves the attempt `uncertain` and blocks automated writes until the operator inspects it. Recovery never performs the original write automatically. After inspecting and correcting the actual record under pause, an operator may explicitly close an uncertain attempt as unresolved. Keep its replay receipt and never report that attempt as a successful write.
- Replay keys and terminal proposal metadata prevent a later duplicate from recreating an entry an operator intentionally removed. Pause and verify the worker has reconciled interrupted writes before any manual correction. While paused, edit/save/close the staging file and resume only after the record and unresolved attempts have been reviewed.

## Data retention

The staging record retains the approved task rendered as Markdown. Pending candidates and write-intent state are private local pilot data. Terminal outcomes retain IDs, timestamps, route and actor identifiers where needed, digests, fixed reason codes, and delivery status, with candidate text cleared. Remove the pilot state once the household closes the pilot and has finished reconciliation. The model provider receives only the explicitly approved fixture text and fixed prompt under the approved provider policy. Diagnostic logs and local status output are metadata-only.

## Implementation field names

| Entity | Field names |
| --- | --- |
| Configuration | `botId`, `botUsername`, `chatId`, `topicId`, `requesters`, `confirmers`, `operators`, `provider`, `model`, `approvedFingerprints`, `directory`. |
| Pilot state | `identity`, `paused`, `generation`, `earliestMessage`, `offset`, `lastPoll`. |
| Outcome entry | `messageKey`, `kind`, `disposition`, `at`, `reason`, `proposalId`. |
| Proposal | `id`, `requestKey`, `generation`, `authorId`, `task`, `previewDelivery`, `baseDigest`, `state`, `intent`, `resultDelivery`. The intent contains `beforeDigest`, `afterDigest`, and the operation ID, which is the proposal ID. |
| Markdown task | `summary`, `owner`, `timing`, `context`, `operationId`. The [proposal contract](contracts/telegram-pilot.md#pi-proposal-boundary) defines field shape and limits. |
