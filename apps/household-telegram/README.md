# Legacy `household-telegram` (Deprecated by Spec 019)

`apps/household-telegram` and its isolated `/var/lib/household-telegram/tasks.md` task file are superseded by **`apps/household-agent`** (`household-agent.service`).

## Cutover & Retirement Steps on `kind2`

1. Deploy `spiti.service` (`notes-kind2 serve /var/lib/spiti/peer /var/lib/spiti/markdown --control-socket /run/spiti/peer.sock`) and verify `/usr/local/bin/spiti list --json`.
2. Deploy `household-agent.service` and point Caddy's `household-bot.f7z.io/telegram/webhook` upstream at `127.0.0.1:3420` (reusing `/opt/household-telegram/whisper`).
3. Stop and disable `household-telegram.service`:
   ```sh
   sudo systemctl disable --now household-telegram.service
   ```
4. Archive `/var/lib/household-telegram/tasks.md` read-only (`chmod 0444`) after copying any remaining tasks into the live Spiti+ workspace. Zero new tasks are written outside Spiti+.
