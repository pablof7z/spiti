# Command contract

```text
spiti [--socket PATH] --group NAME_OR_UUID search [--text TEXT] [--view FILE|-] [--as-member UUID] [--time-zone IANA_ZONE]
```

With only text, search uses the notes presentation. Read a query file from disk or use `--view -` for standard input. Add `--text` to refine a query. When `--as-member` is absent, Me resolves to the current peer member if available.

## Write a query

Use `viewAs` for `notes`, `todos`, `calendar`, or `contacts`. Use `sort` with `updatedAt`, `createdAt`, `due`, `title`, or `matchingCount`. A leading minus sign sorts descending. The defaults are notes and most recently updated first.

A filter rule is `[field, operator, value]`. Combine rules with `all` and `any`, which can be nested. Omit the value for `exists` and `empty` where supported.

```json
{
  "viewAs": "todos",
  "sort": "due",
  "where": {
    "all": [
      ["status", "!=", "done"],
      ["assigned", "in", ["me", "unassigned"]],
      ["path", "under", "projects/move-to-platy-gialos"],
      ["tags", "in", ["#option1", "#option2"]],
      ["tags", "not in", ["#blocked"]],
      {"any": [
        ["created_at", ">=", [7, "days", "ago"]],
        {"all": [
          ["due", ">=", [0, "days", "in the future"]],
          ["due", "<=", [7, "days", "in the future"]]
        ]}
      ]}
    ]
  }
}
```

Use `=` and `!=` for equality, `in` and `not in` for lists, `under` for path prefixes, and `contains` for substring matches. Date comparisons accept `<`, `<=`, `>`, and `>=`. Use an ISO date such as `"2026-12-14"` or a relative date such as `[7, "days", "ago"]` or `[14, "days", "in the future"]`. The amount is any non-negative whole number of calendar days in the search time zone. `[0, "days", "in the future"]` means today. A due cutoff by itself includes overdue items. Add a lower bound to search an upcoming window. Named frontmatter fields take the form `property:Priority`.

The app saves personal and shared views using this query schema alongside optional metadata such as `id` and `title`. Updated app versions read existing saved views and use this schema when writing them again.

## Read the result

The output includes `group_id`, `matchingCount`, `matchingNotePaths`, `entries`, `todoGroups`, and `calendarItems`. Counts and ordering come from Spiti's evaluator. An empty successful search returns the same structure with zero matches. The command needs the paired `spiti-search-engine` executable beside `spiti`.
