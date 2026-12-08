# Quickstart: Verify household task capture

Live task commands run in the configured Telegram groups. The shared bot delivers updates to the Kind2 webhook.

Set `HOUSEHOLD_BRAIN_DUMP_CHAT_ID` in the service environment to enable the dedicated Brain dump group alongside Household Mgmt. The bot needs visibility into ordinary messages in that group. Use local Ollama. Plain text and voice notes from authorized requesters can reach Pi without a command. Task confirmations must come from the group that received the preview.

Voice capture uses `/usr/bin/ffmpeg` and multilingual Whisper Base on Kind2. Install whisper.cpp `v1.8.3` as `/opt/household-telegram/whisper/whisper-cli` and the [multilingual Base model](https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin) as `/opt/household-telegram/whisper/base.bin`. Use the local Ollama provider for voice capture.

## Local checks

Use Node.js 24 LTS from the repo root. These checks use a fake Telegram transport, fake proposer, and temporary task records.

```sh
npm --prefix apps/household-telegram ci
npm --prefix apps/household-telegram run typecheck
npm --prefix apps/household-telegram test
```

The suite should cover the real command handler with fake boundaries, the real Markdown and SQLite stores in temporary directories, blocked traffic before Pi, conflict handling, replay, and restart at the write-intent and replacement boundaries. Confirm that an uncertain Telegram reply never creates a second task. Simulate a manual edit completed before confirmation and verify it survives. Test the supported pause-and-edit protocol separately.

## Deployed setup

1. Set `HOUSEHOLD_ENROLL_CHAT_ID` on Kind2 to the numeric ID of the authorized Telegram supergroup. Send `/setup@transparent_agent_bot` in that group from the designated Telegram account. The bot enrolls the group and starts paused.
2. Send `/resume@transparent_agent_bot`. After the acknowledgment, send `/capture@transparent_agent_bot Refill the guest-room water jug` and use the exact confirmation command from the preview.
3. Check `https://household-bot.f7z.io/healthz` and use local operator status on Kind2 for workflow state. Updates outside the configured group are dropped before Pi use or storage.

The Kind2 service uses `/var/lib/household-telegram` for state, `/etc/household-telegram.env` for credentials, and loopback port `3417` behind Caddy. `HOUSEHOLD_TELEGRAM_TOKEN` and `HOUSEHOLD_WEBHOOK_SECRET` are required for an alternate installation. Set a provider credential only for a provider requiring one. The local Ollama backend runs on Kind2.

## Private configuration

Save the operator configuration with mode `0600` and give its task directory mode `0700`. Replace the illustrative IDs, directory, provider, and model with the actual deployment values. The configured username excludes the leading `@`. The examples below are synthetic. Approve the provider and replace the fixture hashes if using different examples.

```json
{
  "botId": 1000000,
  "botUsername": "example_household_bot",
  "chatId": -1000000001234,
  "requesters": [
    10001
  ],
  "confirmers": [
    10001
  ],
  "operators": [
    10001
  ],
  "provider": "ollama",
  "model": "qwen2.5:1.5b",
  "approvedFingerprints": [
    "f1bfd9d145414937f4e2855817dea92b1e8fc6a56461b8a2e0f679941d758d21",
    "672a50e0df3e4ea0e4bb4fd45919e812404d41bc64a4511af90bc32fdec6b344",
    "98d55428c8270264dad6b3fdce8d042c44f69191a4e23500e12df87adbb2cac3"
  ],
  "directory": "/absolute/path/to/private-task-directory"
}
```

The fixture hashes above correspond to these exact capture bodies, with any leading or trailing whitespace removed:

- Refill the guest-room water jug
- Ask Sam to check the spare batteries before Friday
- Put the clean towels in the hall cupboard

Initialize the designated directory's `tasks.md` with `# Household tasks` on its first line. `pilot:status` works after the pilot database has been initialized and does not use either credential.

## Live verification

| Check | Expected outcome |
| --- | --- |
| Capture and confirm each approved fixture. Inspect the preview and the Markdown before and after confirmation. | One accurate task per confirmed proposal. Both responses appear in the configured group. No pre-confirmation write. |
| Send an ordinary message, a command in another group, and a request or confirmation from a participant lacking the role. | No off-scope replies or writes. Confirm via sanitized status and local instrumentation that ignored content never reached Pi. |
| Decline one proposal. Pause with another proposal pending, try its confirmation, then resume and retry the old reference. | No write from either proposal. A fresh request in the new generation can succeed. |
| Send an authorized voice note explicitly asking to add a task. | One preview labeled as coming from a voice note. No pre-confirmation write. |
| Attempt a capture outside the approved fixture list. | Generic rejection in the authorized group, no provider call, no task change. |
| Repeat confirmation after a successful save, then pause and amend or remove just that task. | Exactly one original addition, other tasks preserved, and status still identifies the completed operation. The old confirmation cannot recreate a manually removed task. |

Use the local suite for injected save failures and delivery timeouts. For manual correction, send the pause command, verify durable pause and reconciled status locally, then edit/save/close the task record before resuming. Keep the task file out of editors or sync jobs that can save while the service is active. If reconciliation leaves an uncertain attempt, keep the pilot paused, stop the worker, inspect and correct the actual record, then close that attempt with the documented reference. Restart and resume only after local status reports the record is ready.

Record the number of correct captures, median active time including confirmation and correction, and unwanted interventions. Compare with the manual runs and record blocked or failed cases without retaining raw group messages.
