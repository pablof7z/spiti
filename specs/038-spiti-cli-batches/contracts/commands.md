# CLI contract

```text
spiti [--socket PATH] groups [--json]
spiti [--socket PATH] --group NAME_OR_UUID edit --manifest FILE [--dry-run]
spiti [--socket PATH] --group NAME_OR_UUID properties list PATH
spiti [--socket PATH] --group NAME_OR_UUID properties get PATH KEY
spiti [--socket PATH] --group NAME_OR_UUID properties create PATH KEY --value TEXT --base-sha256 HEX
spiti [--socket PATH] --group NAME_OR_UUID properties update PATH KEY --value TEXT --base-sha256 HEX
spiti [--socket PATH] --group NAME_OR_UUID properties delete PATH KEY --base-sha256 HEX
```

The manifest uses `{"version":1,"edits":[{"path":"audit/findings.md","file":"findings.md"}]}`. Relative files are resolved beside the manifest. Add `base_sha256` for replacement. Markdown files and the encoded request are bounded to the peer's existing request limit. Both preview and apply produce JSON. The CLI exits 3 if any path rejects the requested change. Fatal input, group or connection errors exit nonzero.

Results distinguish `would_create`, `would_replace`, `created`, `replaced`, `already_current`, `conflict`, `locked`, `not_found`, and `error`. Preview provides before and after text for proposed changes. Responses include the group ID. `sync` reports `unconfirmed` or `coverage_confirmed` for the locally saved note. A transport error leaves the current attempt's result unknown. Rerunning the same manifest reconciles completed entries by content equality.

Property commands print JSON. Read output includes the original YAML value and the note digest. Create and update take plain text via `--value` or an explicit JSON value via `--value-json`. Mutations use revision guards and preserve the lock workflow.
