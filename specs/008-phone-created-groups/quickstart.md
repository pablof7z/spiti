# Run a folder peer

Build `notes-kind2` with `cargo build --locked --release -p notes-kind2`. On an enrolled iPhone, open **Settings → Invite someone** and create an invite for the folder peer. Use a fresh private state directory and a Markdown directory.

```sh
umask 077
mkdir -p "$HOME/Sync/household"
notes-kind2 join "$HOME/.local/state/household"
# Paste the invite on its own line, then press Control-D to finish input.
notes-kind2 serve "$HOME/.local/state/household" "$HOME/Sync/household"
```

Leave `serve` running to keep the notes reachable while the iPhones are offline. The folder contains the synced Markdown and `.household.json`. Changes to Markdown and the people file are incorporated into the replica. An enrolled folder peer can create an additional invite with `notes-kind2 invite STATE OUTPUT DISPLAY_NAME`.

Run the Rust workspace checks with `cargo test --locked --workspace`. To verify that the folder peer keeps serving after a restart with the creator offline, run `cargo test --locked -p notes-kind2 --test peer_service -- --ignored`. This check uses disposable data and public Iroh discovery.

On an iPhone simulator, use the `HouseholdNotesUIReview` scheme to exercise Settings, create and join entry points, invite generation, and unlink. The test `testCreateInviteUnlinkAndReopenNotes` captures the changed screens.
