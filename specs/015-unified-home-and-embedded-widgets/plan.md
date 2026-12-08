# Implementation Plan: Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links

**Branch**: `master` (tracked as `015-unified-home-and-embedded-widgets`) | **Date**: 2026-12-07 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/015-unified-home-and-embedded-widgets/spec.md`

## Summary

Unify Spiti+'s separate **Home** and **Notes** tabs into a single **Home** destination rooted at `/README.md` (reducing top-level navigation to **Home** and **Contacts** on iPhone tabs and iPad/Mac sidebar), replace the retired static Home dashboard with Obsidian/Opensidian-style fenced Markdown embedded widgets (`pinned`, `recent`, `due`) rendered inline inside `BlockNoteEditor`, and add special inline `[[todo:...]]` Markdown links (including path regex/prefix and YAML frontmatter property filtering such as `status=blocked`) that push pre-filtered `TodosView` directly onto the active navigation stack.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+)  
**Primary Dependencies**: SwiftUI, UIKit (TextKit 1 `NSLayoutManager` in `BlockNoteEditor` / `MarkdownPresentation`), existing `NotesPeer` Swift package (zero Rust changes)  
**Storage**: Existing local SQLite/Loro synced Markdown workspace + Mac local folder mode via `WorkspaceStore` (plain `.md` files with YAML frontmatter; zero schema or sync protocol changes)  
**Testing**: XCTest (`SpitiTests` unit tests on iOS Simulator & Mac Catalyst) + XCUITest (`SpitiUIReviewTests` with `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL)  
**Target Platform**: iOS 17.5+ (iPhone & iPad) and Mac Catalyst 14.5+  
**Project Type**: Native Apple multi-device app (`apps/ios/Spiti`) managed with XcodeGen (`apps/ios/project.yml`)  
**Performance Goals**: `< 50ms` widget evaluation and `[[todo:...]]` filtering on 100-page workspaces; 60fps scrolling and typing in `BlockNoteEditor`  
**Constraints**: Pure readable Markdown compatible with Obsidian/Opensidian/Git; zero UTF-16 text storage mutation during live widget rendering so Loro sync & live collaborator cursors stay exact; compact 375pt iPhone SE toolbar ergonomics; preserve concurrent Spec 014 (`PageOutlineMode`) changes in shared files  
**Scale/Scope**: Household Markdown workspaces (tens to hundreds of `.md` files, offline-first)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass — zero automated writes or background mutations; existing `/README.md` files are never modified on upgrade; users explicitly author or insert widget blocks and `[[todo:...]]` links.
- **II. Privacy by Default**: Pass — 100% local/on-device evaluation against the existing workspace index; zero external requests or telemetry.
- **III. Clear App Ownership**: Pass — simplifies Spiti+ navigation (2 top-level destinations instead of 3), requires zero backend/sync changes, and stores widgets and links as clean, human-readable fenced Markdown and wikilinks editable in Obsidian/Opensidian/Git.
- **IV. Reliable and Reversible Changes**: Pass — non-destructive inline rendering (raw Markdown stays source of truth; editing or deleting a widget is ordinary text editing with full undo/sync reversibility).
- **V. Verification on Real Workflows**: Pass — unit tests for widget parsing/evaluation and `[[todo:...]]` filter resolution + simulator UI review and accessibility audits in Light/Standard and Dark/Accessibility-XXXL + Mac Catalyst verification using synthetic workspace data.

*Post-design re-check*: All five principles remain satisfied with zero exceptions.

## Project Structure

### Documentation (this feature)

```text
specs/015-unified-home-and-embedded-widgets/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── checklists/
│   └── requirements.md
└── tasks.md
```

### Source Code (`apps/ios/`)

```text
apps/ios/
├── project.yml
├── Spiti/
│   ├── EmbeddedWidgetModel.swift          # NEW: Fenced widget block parser, config, and live WorkspaceIndex evaluator
│   ├── EmbeddedWidgetView.swift           # NEW: Native SwiftUI inline widget card (Pinned/Recent/Due + Edit button + empty state)
│   ├── TodoLinkModel.swift                # NEW: [[todo:<query>|<label>]] parser, path/property filter models, URL encoding
│   ├── TodosModel.swift                   # UPDATE: Add frontmatterProperties to page groups + pathPattern & propertyFilters to TodoFilterState
│   ├── TodosView.swift                    # UPDATE: Accept TodoViewLaunch (initial title, filters, sort), render removable path/property filter pills
│   ├── MarkdownEditorControls.swift       # UPDATE: Recognize EmbeddedWidgetBlock + TodoLinkSpan in MarkdownPresentation, suppress glyphs outside edit focus, reserve exact vertical height, route spiti-todo-link://
│   ├── BlockNoteEditor.swift              # UPDATE: Host UIHostingController<EmbeddedWidgetCardView> overlays inside textView, manage edit/live toggle, keep DirectoryCardsFooterView below widgets
│   ├── WorkspaceViews.swift               # UPDATE: Unify WorkspaceTab to .home + .contacts, add .todos(TodoViewLaunch) destination, root iPhone Settings/Search toolbar, Insert Widget/Todos Link menu, suppress root cards when recent widget exists
│   ├── WorkspaceSplitView.swift           # UPDATE: Remove .notesRoot; .home owns /README.md; support .todos(TodoViewLaunch) push inside detail NavigationStack
│   ├── WorkspaceSidebarOutlineView.swift  # UPDATE: Top section has only .home + .contacts; drop target for root maps to .home
│   ├── WorkspaceStore.swift               # UPDATE: Starter /README.md template for brand-new empty workspaces (non-destructive for existing workspaces)
│   ├── SearchView.swift                   # UPDATE: Add quick Todos shortcut row with live open count on empty search
│   ├── SpitiCommands.swift                # UPDATE: ⌘1 Home, ⌘2 Contacts (remove redundant Notes command)
│   └── HomeView.swift                     # REMOVE (or retire unused HomeTabView after migrating all references & tests)
├── SpitiTests/
│   ├── EmbeddedWidgetTests.swift          # NEW: Unit tests for widget parsing, options, regex fallback, self-exclusion, evaluation
│   ├── TodoLinkTests.swift                # NEW: Unit tests for [[todo:...]] parsing, path regex/prefix, frontmatter property filters, code-span exclusion
│   ├── Spec010FeatureTests.swift          # UPDATE: Align any Home-specific assertions if needed
│   └── TodosTests.swift                   # UPDATE: Add tests for TodoPathPatternFilter + TodoPropertyFilter
├── SpitiUIReviewTests/
│   └── BlockWorkspaceWorkflowTests.swift  # UPDATE: Verify unified 2-tab Home/Contacts, embedded widgets, [[todo:...]] links, Light/Standard + Dark/AXXXL audits
└── DESIGN.md                              # UPDATE: Document unified Home, embedded Markdown widgets, and [[todo:...]] links
```

## Complexity Tracking

No constitution violations; zero backend/Rust changes. Single-`UITextView` inline widget hosting reuses the proven `NSLayoutManager` glyph-suppression + `paragraphSpacing` + `UIHostingController` subview pattern already shipping in `BlockNoteEditor`.
