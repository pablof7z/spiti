# Data model

- **Group** has a stable UUID and display name from the peer. The CLI resolves the user-facing selector once. The receiver verifies the UUID for a guarded operation.
- **Manifest** has version 1 and an ordered array of entries. Each entry has a Markdown destination, a local content file, and an optional expected SHA-256. Paths are unique under the workspace's comparison rules. A missing digest requests creation.
- **Receipt** records the destination and outcome, the observed or resulting SHA-256, commit ID when a write occurred, and available checkpoint coverage. A preview includes relevant before and after text. Receipts are derived from workspace state. No separate journal is needed for exact-content replay.
- **Property** is a key and YAML value in a note's leading frontmatter. A property read returns the note SHA-256. A property write has an explicit create, update, or delete verb and a revision. The note body and untouched properties remain persisted as authored.
