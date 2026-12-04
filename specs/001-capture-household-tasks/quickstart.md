# Quickstart: Verify household task capture

Live checks run only in Household Mgmt Staging.

## Local checks

Use Node.js 24 LTS from the repo root. These checks use a fake Telegram transport, fake proposer, and temporary staging records.

```sh
npm --prefix apps/household-telegram ci
npm --prefix apps/household-telegram run typecheck
npm --prefix apps/household-telegram test
```

The suite should cover the real command handler with fake boundaries, the real Markdown and SQLite stores in temporary directories, blocked traffic before Pi, conflict handling, replay, and restart at the write-intent and replacement boundaries. Confirm that an uncertain Telegram reply never creates a second task. Simulate a manual edit completed before confirmation and verify it survives. Test the supported pause-and-edit protocol separately.

## Live staging setup

1. Provision a bot identity installed only in Household Mgmt Staging. Keep Telegram privacy mode enabled initially. Confirm it receives addressed commands and can reply in one named staging topic. The production bot belongs to Household Mgmt and is unsuitable for staging-only polling while it remains there.
2. Use a private, local, unsynced directory outside the checkout for the staging `tasks.md`, state, and operator configuration. Initialize `tasks.md` as a readable, valid empty task list. Configure the IDs for bot identity, staging chat, named topic, requesting/confirming testers, and household operator. Verify the bot has no active webhook or competing poller. Do not fetch production updates to discover IDs.
3. Set the approved provider/model and fingerprints for at least three synthetic or explicitly approved capture texts. Agree the expected Markdown entries and cutoff. Run the same examples manually first. Record active time and accuracy. Inject the staging token as `HOUSEHOLD_TELEGRAM_TOKEN` and the approved provider key as `HOUSEHOLD_MODEL_API_KEY` from the operator's private environment. See the [operator contract](contracts/telegram-pilot.md) and [data model](data-model.md) for what the config and status contain.
4. Set `HOUSEHOLD_PILOT_CONFIG` to the absolute path of the private configuration. Run the service, which starts paused for a new pilot. Check status in another shell with the same config path, then send `/resume@<bot>` as the staging operator.

```sh
npm --prefix apps/household-telegram run pilot -- --config "$HOUSEHOLD_PILOT_CONFIG"
npm --prefix apps/household-telegram run pilot:status -- --config "$HOUSEHOLD_PILOT_CONFIG"
```

## Private configuration

Save the operator configuration with mode `0600` and give its staging directory mode `0700`. Replace the illustrative IDs, directory, provider, and model with the actual staging values. The configured username excludes the leading `@`. The examples below are synthetic. Approve the provider and replace the fixture hashes if using different examples.

```json
{
  "botId": 1000000,
  "botUsername": "example_staging_bot",
  "chatId": -1000000001234,
  "topicId": 12,
  "requesters": [
    10001
  ],
  "confirmers": [
    10001
  ],
  "operators": [
    10001
  ],
  "provider": "openai",
  "model": "gpt-4o-mini",
  "approvedFingerprints": [
    "f1bfd9d145414937f4e2855817dea92b1e8fc6a56461b8a2e0f679941d758d21",
    "672a50e0df3e4ea0e4bb4fd45919e812404d41bc64a4511af90bc32fdec6b344",
    "98d55428c8270264dad6b3fdce8d042c44f69191a4e23500e12df87adbb2cac3"
  ],
  "directory": "/absolute/path/to/private-staging-directory"
}
```

The fixture hashes above correspond to these exact capture bodies, with any leading or trailing whitespace removed:

- Refill the guest-room water jug
- Ask Sam to check the spare batteries before Friday
- Put the clean towels in the hall cupboard

Initialize the designated directory's `tasks.md` with `# Staging tasks` on its first line. `pilot:status` works after the pilot database has been initialized and does not use either credential.

## Live verification

| Check | Expected outcome |
| --- | --- |
| Capture and confirm each approved fixture. Inspect the preview and the Markdown before and after confirmation. | One accurate task per confirmed proposal. Both responses appear in the named topic. No pre-confirmation write. |
| Send an ordinary message, General root message and reply, a command in another named staging topic, and a request or confirmation from a staging participant lacking the role. | No off-scope replies or writes. Confirm via sanitized status and local instrumentation that ignored content never reached Pi. |
| Decline one proposal. Pause with another proposal pending, try its confirmation, then resume and retry the old reference. | No write from either proposal. A fresh request in the new generation can succeed. |
| Attempt a capture outside the approved fixture list. | Generic rejection in the authorized topic, no provider call, no task change. |
| Repeat confirmation after a successful save, then pause and amend or remove just that task. | Exactly one original addition, other tasks preserved, and status still identifies the completed operation. The old confirmation cannot recreate a manually removed task. |

Use the local suite for injected save failures and delivery timeouts. For manual correction, send the pause command, verify durable pause and reconciled status locally, then edit/save/close the staging record before resuming. Keep the staging file out of editors or sync jobs that can save while the service is active. If reconciliation leaves an uncertain attempt, keep the pilot paused, stop the worker, inspect and correct the actual record, then close that attempt with the documented reference. Restart and resume only after local status reports the record is ready.

Record the number of correct captures, median active time including confirmation and correction, and unwanted interventions. Compare with the manual runs and record blocked or failed cases without retaining raw topic messages.
