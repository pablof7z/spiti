# Verify search

Run `apps/backend/scripts/build-search-engine.sh` to build the evaluator with the host Swift toolchain. Put the resulting executable beside the corresponding `spiti` binary. Run the synthetic search fixture with the matching CLI and peer binaries.

```sh
cargo build --locked --release -p notes-kind2 --bins
engine_dir=$(swift build --package-path build/spiti-search -c release --show-bin-path)
python3 apps/backend/tests/search_cli.py \
  target/release/spiti target/release/notes-kind2 "$engine_dir/spiti-search-engine"
```

For a text search, try `spiti --group "$group_id" search --text "#architecture"`. To use nested rules, pass an app Saved View JSON object via `--view query.json`. The [Saved Views spec](../034-saved-search-views/spec.md) describes the rule behavior.
