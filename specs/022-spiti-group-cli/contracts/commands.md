# Command contract

```text
spiti group create GROUP --display-name CREATOR
spiti group invite GROUP --name RECIPIENT
spiti group serve GROUP
```

All commands trim names. Names must be 1–120 UTF-8 bytes and may not contain control or line separator characters. Group names are case-sensitive. `SPITI_STATE_DIR` can override the default private state location.

Create prints the group UUID and invite prints a single HTTPS bearer URL. Both work offline and are repeatable with the same arguments. Serve writes readiness to stderr once the relay is connected and keeps the peer online until interrupted. Administrative commands require the serving process to be stopped for that group. An unavailable relay, invalid invocation, revoked invitation, unknown group or occupied store fails with a nonzero exit status and a stderr diagnostic.
