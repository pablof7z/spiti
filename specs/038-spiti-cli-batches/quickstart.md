# Verify the CLI workflow

Run `cargo test --locked -p notes-kind2 --test cli_batches`. The test starts peers on disposable sockets, checks each request against both groups, previews and applies Markdown, and reads back the resulting text and revisions. It also checks that changing individual properties preserves other note bytes.

To publish a linked audit, prepare a manifest for the child Markdown files. Run it with `--dry-run` and inspect the JSON. Apply the same manifest using the group's UUID. Publish the index in a second batch once the child receipts are successful.
