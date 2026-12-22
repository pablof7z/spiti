# Feature Specification: Formalized Template Notes (`type: template`)

**Feature Branch**: `feat/templates`
**Status**: Approved (KISS v1)

## Overview

Spiti+ formalizes templates as first-class Markdown notes declaring frontmatter `type: template`, with optional frontmatter YAML `vars:` defining free-text prompt variables. Any template note can be instantiated from the Launcher (`New from Template: <Name>` globally or inside a Tab-scoped folder) or referenced by a Path Quick Action. When a template declares `vars:`, Spiti+ prompts the user for values before creating any note; cancelling (`Esc` or Cancel) aborts atomically with zero files written and stops the triggering flow (including Quick Actions).

## Locked Decisions (Pablo)

1. **Template metadata location:** Frontmatter YAML `vars:` (extends `NoteDocument`'s structured multiline frontmatter block mechanism alongside `views:`).
2. **Variable kinds (v1):** Free-text prompts only — no variable kinds (`note`, `choice`, etc.) in v1.
3. **Note/wikilink accessors (v1):** Skipped for KISS v1 — pure `{{var}}` string substitution unified with existing `{{date}}`, `{{datetime}}`, `{{parent}}`, `{{parent_slug}}`, `{{user}}`.

## User Scenarios & Acceptance Criteria

### US1 — Author a `type: template` Note
- A user creates a template via Launcher `New Template` (global or folder-scoped) or sets `type: template` on any existing note anywhere in the workspace.
- In the Properties inspector/sheet, a `type: template` note shows a native **Template Variables** editor to add, edit, reorder, and delete free-text variables (Name, optional Label, optional Default), persisted directly to YAML `vars:` in frontmatter without making the rest of frontmatter opaque.
- Raw Markdown editing / CLI authoring supports both shorthand string lists (`vars: [topic, owner]`) and structured entries (`vars: [{ name: topic, label: "Topic", default: "Sync" }]`).
- `type: template` notes display a distinct `doc.on.doc` icon in Sidebar, Launcher, and Search when no custom icon is set.

### US2 — Default Exclusion from Views, Todos, and Calendar
- `type: template` notes are excluded by default from Notes/Contacts/Kanban Views, Todos, Calendar, and tag/property suggestions (mirroring `type: view`) so placeholder checkboxes (`- [ ]`), dates, and default properties inside template notes never pollute active work views.
- A Notes or Kanban View or a notes query that explicitly asks for `type = template` returns matching templates. The Type criterion offers **Templates** in those presentations; Contacts, Todos, and Calendar retain their specialized item types.
- `type = note` queries exclude contacts, views, and templates consistently across iOS/Mac (`ViewEvaluator`, `WorkspaceSearchIndex`) and Rust (`crates/notes-peer/src/search_index.rs`).

### US3 — Instantiate a Template & Atomic Cancel
- Every `type: template` note appears as a runnable Launcher command (`New from Template: <Title>`) globally (targeting the active folder) and inside any Tab-scoped folder (targeting that scoped folder).
- Running a template with zero `vars` renders and opens a new draft immediately.
- Running a template with one or more `vars` opens a native prompt sheet prefilled with any defaults (with built-in placeholders like `{{date}}` expanded), auto-focusing the first field. Pressing Return advances through fields and submits on the last field; pressing `Esc` or tapping `Cancel` aborts with zero drafts opened and zero files written.
- On submit, `{{var}}` and built-in placeholders are substituted across the note title, body, and copied default properties. `type: template` and `vars:` are never copied to the created note; if `note_type` is present on the template, it sets `type:` on the created note.

### US4 — Path Quick Actions Backed by `type: template`
- A `PathQuickAction` can optionally reference a `type: template` note by canonical logical path (`template_path`), selected via a native `Picker` in `PathQuickActionEditorView`.
- Triggering a template-backed Quick Action runs the exact same template prompt & render pipeline, overlaying Quick Action `defaultTitle`, `bodyTemplate` (when template body is empty), and `properties` on top, then opening the rendered draft in the Quick Action's `targetDirectory` and `openMode` (Split Right, Split Below, Current Pane, New Tab, New Window).
- Cancelling the variable prompt aborts the Quick Action completely — no draft, no file, no pane opened.

## Non-Goals (KISS v1)
- No variable `kind` types (`note` picker, `choice`, `date`), no filtered Quick Open picker mode, no dot-accessors (`{{var.title}}`).
- No dedicated mandatory `/templates` directory — `type: template` notes live anywhere.
