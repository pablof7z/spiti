# Data model

A task is a parsed checklist line anchored by its path, UTF-16 location and raw line. Its checked state, in-file list parent, and optional linked path are derived metadata.

A Todo section identifies the file containing the root of a displayed task tree. A rendered row carries its source task, depth, immediate visible parent, and matching state. The same indexed task appears once. The completed count counts matching stored checkboxes.

A local structural edit records the source path and exact before/after Markdown for Undo. This receipt is transient and never syncs. The edited Markdown syncs through the normal note pipeline.
