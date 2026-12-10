# Verify the group CLI

Build and exercise the binary using disposable data:

```sh
cargo test -p notes-kind2 --test spiti_groups
cargo test -p notes-kind2 --test spiti_groups -- --ignored
```

The second command requires public Iroh relay and discovery access. It starts the
CLI peer, joins the group as a second Spiti peer and verifies the group and roster.

To create and host a group in a terminal:

```sh
cargo install --path apps/backend --bin spiti --locked
spiti group create Sync --display-name 'Mac'
spiti group invite Sync --name 'Pablo'
spiti group serve Sync
```

After the relay reports readiness, send the invite URL privately to the recipient
and have them open it on their iPhone. Keep the host running. To issue another
invitation, stop the host, create the link and restart the host.
