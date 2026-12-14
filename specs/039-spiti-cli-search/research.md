# Research

- `SearchView` builds a Saved View and calls `SavedViewEvaluator`, which also evaluates saved filters. The same Swift evaluator and workspace index built as an independent macOS executable and matched nested rules, dynamic assignees, negation, relative dates, and calendar time zones in a synthetic run.
- A separate Rust implementation would also need to replicate linked todo traversal, frontmatter parsing, hashtag detection, calendars, and sorting. Build the actual Foundation sources instead.
- The shared index needs NotesPeer's path normalizer. Generate host-native bindings and link the existing Rust archive. Use a host-neutral module map. Linux requires host linking and execution verification.
