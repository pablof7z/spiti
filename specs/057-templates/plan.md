# Implementation Plan for Note Templates

## Document and index boundaries

- `NoteDocument` owns frontmatter row recognition, preservation, and structured YAML reads and writes. The template model reads an ordered sequence of names or mappings with `name`, `label`, and `default`. The editor and renderer use the same variable-name grammar.
- Document classification determines the template icon, content exclusions, and Swift search candidate postings. Rust extracts one document kind and projects it into the SQL index. The index version advances so existing note metadata is reindexed.
- Template listings use index metadata. The store loads and checks the selected template when preparing a launch. A stale Quick Action reference shows an unavailable state. Actions with inline content alone continue through the shared renderer.

## Launch and authoring

- A typed command target identifies a template and optional folder scope. Launcher uses the same command descriptor and dispatch for global and scoped entries.
- Launcher and Path Quick Actions call the same prompt and draft flow. The prompt presents ordered native text fields, expands defaults, and supports keyboard navigation. Cancel clears the pending launch before draft creation. Draft preparation requires a submitted value for each declared variable.
- The renderer expands placeholders once across title, body, and default properties, strips template metadata, and layers Quick Action configuration before draft creation. A confirmed draft uses the existing destination and pane navigation.
- The Properties inspector opens a native list and detail form for editing variables. The Quick Action editor uses a native template picker with a canonical path binding.

## Verification

- Run Android and iOS guardrails, host Bazel build, formatting and tests, standalone Swift search checks, and focused Apple tests. Rebuild Android native artifacts on M1 because the notes peer index changes.
- Use synthetic templates to verify ordinary and explicit template queries, cancellation and retry, target folder and pane behavior, and preservation of inline Quick Actions.
- Review actual iPhone screenshots in light and dark at standard and accessibility text sizes. Exercise Escape and Return on Mac Catalyst.
