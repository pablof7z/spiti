# Expressive search through the Spiti CLI

An agent can run the same query as Spiti Search and Saved Views against an explicitly selected group. It can submit a Saved View as JSON, supply search text, and get ordered Markdown paths, todo items, and calendar matches as structured results.

- The CLI accepts the existing Saved View representation with recursive All/Any rules, date presets, relative dates, assignees, tags, properties, and sort choices.
- The evaluation uses the active group's note snapshot, the requested member for “Me,” and the local calendar/time zone or explicit override. A missing member can use the peer's current member. Query output includes the verified group.
- Search leaves notes unchanged. The only process receiving note text is the local Spiti evaluator installed beside the CLI.
- Verify a nested query against notes containing included and excluded tags, open and done items, a nearby folder name, and dates. Verify member and time-zone overrides, plain-text and empty results, and group isolation.
