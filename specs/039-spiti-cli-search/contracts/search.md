# Command contract

```text
spiti [--socket PATH] --group NAME_OR_UUID search [--text TEXT | --view FILE] [--as-member UUID] [--time-zone IANA_ZONE]
```

A Saved View file may be combined with `--text` and may be read from standard input with `--view -`. With only text, search uses the app's default notes presentation. When `--as-member` is absent, Me resolves to the current peer member if available.

The output includes `group_id`, `matchingCount`, `matchingNotePaths`, `entries`, `todoGroups`, and `calendarItems`. Counts and ordering come from Spiti's evaluator. An empty successful search returns the same structure with zero matches. The command needs the paired `spiti-search-engine` executable beside `spiti`.
