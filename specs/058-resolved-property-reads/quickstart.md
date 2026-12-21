# Verify note queries and archive visibility

Build the CLI and the Swift evaluator, then run the end-to-end checks in a disposable group.

```sh
tools/bazelw build //apps/backend:spiti
apps/backend/scripts/build-search-engine.sh
python3 apps/backend/scripts/verify-note-query.py \
  bazel-bin/apps/backend/spiti \
  build/spiti-search/.build/release/spiti-search-engine
```

`spiti read -g personal --created-by me --sort=-createdAt --limit 1` selects and reads the newest note created by the current member. The smoke test exercises the same command with synthetic data. It also checks an archived note and descendant, an inherited View with an archived base, malformed View input, and a rename and path reuse between selection and evaluation.

For shorter option help run `spiti read -h`. For canonical rule tuples, named Views, JSON query input and evaluation context run `spiti read --help`.

Run the required Bazel checks and the archive-items and tree-and-view-switching verification drives before delivery. The host tests include a catalog-only archive-parent removal and a recursive read that excludes an archived linked child.
