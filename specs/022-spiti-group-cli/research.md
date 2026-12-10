# Research

## Group ownership

**Decision** — Give CLI groups separate checkpoint databases and reuse `LocalNotes` for operations.

**Rationale** — Its creation and invitation operations already use the same membership records as iOS. Checkpoint updates replace snapshots, so only one process should own a database.

**Alternatives considered** — Directly editing the Mac app's registry or database could race the open app and depends on its active group. The planned Spec 019 socket serves a different workflow.

## Invitation and hosting

**Decision** — Use the app's HTTPS fragment format, store a retry record alongside the membership update, and host the original endpoint until the iPhone can join.

**Rationale** — The recipient needs a reachable peer with the roster update. Iroh's bound socket can precede relay readiness. A Tokio process must retain the endpoint. SQLite's existing checkpoint-plus-settings transaction can commit the retry record and membership together.

**Alternatives considered** — Exiting as soon as the link is issued would leave a brand-new group unreachable. A local control socket adds a protocol and lifecycle to two offline administrative commands.
