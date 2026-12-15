# Implementation Plan: Member Mentions Tracking and Filtering

**Branch**: `044-member-mentions-filter` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/044-member-mentions-filter/spec.md`

## Summary

Add first-class household member-mention tracking and filtering across Spiti+ (iOS, iPad, Mac Catalyst) and Spiti CLI Search:
1. Introduce a single canonical parser (`WorkspaceMentions`) that extracts both structured `[@Name](household-member:<uuid>)` mentions and plain-text `@handle` mentions matching active, non-hidden members of the active household roster (excluding emails, URLs, inline code, and fenced code blocks).
2. Strictly decouple `Mentions` from `Assigned` across `WorkspacePageFilterMetadata`, `WorkspaceIndex`, `TodosModel`, `CalendarModel`, and `SavedViewEvaluator` so body/item `@mentions` satisfy `Mentions` only and explicit `Assigned to` satisfies `Assigned` only.
3. Add `FilterField.mentions` (`"mentions"`) to Saved Views, Search Tier 1 (`@<member>`), the native Filter Builder (`SavedViewFilterEditor`), and Spiti CLI Search (`control_socket.rs` + `spiti-search-engine`).
4. Render both structured and plain-text member mentions with consistent non-tappable inline pill styling in both edit mode (`MarkdownProseStyler` / `UITextView`) and read mode (`MarkdownReadView` / `SwiftUI.Text` + `UITextView`).

## Technical Context

**Language/Version**: Swift 5.0 (iOS/Mac Catalyst app & `spiti-search-engine`), Rust (edition 2024, `apps/backend` daemon & `spiti` CLI)

**Primary Dependencies**: SwiftUI, UIKit, `swift-markdown` (0.7.3), `Yams` (6.2.2), `NotesPeer` (local Swift package), `serde_json` / `uuid` (Rust)

**Storage**: Human-readable local Markdown files synced via `NotesPeer` CRDT; Saved Views stored in `.settings.json` (shared) and `personal-views.json` (personal) — no schema migration or Markdown rewriting required

**Testing**: XCTest (`SpitiTests` on iOS Simulator + `SavedQueryTests` in `build/spiti-search`), `cargo test --locked --workspace`, `python3 apps/backend/tests/search_cli.py`, `python3 apps/ios/scripts/check-ios-guardrails.py`

**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (macOS 14.5+), plus macOS CLI (`spiti` + `spiti-search-engine`)

**Project Type**: Native iOS/macOS app + Rust daemon/CLI + shared Swift search evaluator

**Performance Goals**: Sublinear index rebuilds (cached per page with roster-signature invalidation), zero main-thread blocking on folder reconciliation, instant live filter updates on toggle

**Constraints**: Offline-first; human-readable Markdown source of truth; iOS 26.0+ direct targeting (no `#available` guards); single canonical mention parser shared across editor, reader, index, evaluator, and CLI; real native SwiftUI/UIKit components only

**Scale/Scope**: Household workspaces (tens to low thousands of Markdown notes, 2–20 household members)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — Read-only indexing, styling, and filtering; no automated writes or unsolicited agent triggers.
- **II. Privacy by Default**: PASS — All mention parsing, roster resolution, and query evaluation run 100% locally inside the active household group; hidden/inactive members are excluded from plain-text handle matching; no external network calls.
- **III. Clear App Ownership**: PASS — Plain-text `@handle` mentions remain human-readable Markdown files (no silent rewriting into UUID links); single shared Swift parser `WorkspaceMentions` is compiled into both `Spiti` and `spiti-search-engine`.
- **IV. Reliable and Reversible Changes**: PASS — No destructive file writes; existing Saved Views using `Assigned` remain structurally valid and evaluate cleanly against explicit assignment.
- **V. Verification on Real Workflows**: PASS — Verified with synthetic household members and notes across XCTest unit tests, runtime UIKit hierarchy tests, CLI search parity tests, and iOS Simulator visual checks (Light/Dark/Accessibility Dynamic Type).

*Post-Design Re-Check*: All Phase 1 artifacts (`data-model.md`, `contracts/mentions-filter-contract.md`, `quickstart.md`) preserve all five principles with zero violations.

## Native UI Surface & Platform Component Plan

Every UI change in `apps/ios/` commits exclusively to real native SwiftUI / UIKit platform components (zero custom list mimics, zero `.ultraThinMaterial`/`.thinMaterial` fake chrome, zero custom press-highlight cells):

| UI Surface | Native Platform Class | Planned Change | Positive Runtime UIKit Hierarchy Test |
| --- | --- | --- | --- |
| Filter category picker (`SavedViewFilterEditor`) | Existing `SwiftUI.Menu` / `SwiftUI.List` + `Section` (`UICollectionView` / `UITableView` backed) | Add `FilterBuilderCategory.mentions` (`title: "Mentions"`, SF Symbol `"at"`). | Mount `SavedViewFilterCriterionView(field: .mentions, ...)` in `UIHostingController` and assert native `UICollectionView` / `UITableView` and `UISwitch` instances exist in the live UIKit view hierarchy (`SavedViewsTests` / `SavedViewFilterEditorTests`). |
| Mentions criterion editor (`SavedViewFilterEditor`) | Existing `SwiftUI.List` / `Form` + `Section` + `SwiftUI.Toggle(..., isOn:).toggleStyle(.switch)` hosted inside existing `.popover` (iPad/Mac) / `.sheet` (iPhone) | Add `mentionsPickerSection` with native `Toggle` switches for `Current user`, `Any mention` / `No mentions`, `Exclude`, and each active roster member (mirroring `assignedPickerSection`). | Same `UIHostingController` test verifies native `UISwitch` count matches `Current user` + `Exclude` + active roster members, and toggling updates the `FilterRule` live. |
| Search Tier 1 `@<member>` lookup (`SearchView`) | Existing `SwiftUI.List` + `.searchable(placement: .automatic)` (`UISearchController`) | Extend query matching in `WorkspaceIndex.search` so typing `@<member>` matches notes mentioning that member without adding custom search chrome. | Verified via `WorkspaceIndex` / `SavedViewsTests` + existing `SearchView` native `.searchable` integration. |
| Edit-mode inline mention pill (`SegmentedProseTextView`) | Existing `UITextView` (`MarkdownInputTextView`) + `NSAttributedString` (`.foregroundColor`, `.segmentedPillColor`) | Style both structured `[@Name](household-member:...)` and plain-text `@handle` member mentions with existing pill attributes; exclude member mentions from `styledLinks` so tapping places the caret normally (non-tappable). | Unit test on `MarkdownProseStyler.style(...)` + `SegmentedProseTextView` (`UIHostingController` mounting `UITextView`) asserting both structured and plain member mentions receive `.segmentedPillColor` and produce zero `styledLinks` entries. |
| Read-mode inline mention pill (`MarkdownReadView`) | Existing `SwiftUI.Text` (iOS) and `UITextView` (`MacSelectableLinkTextView`, Mac Catalyst) | Render `MarkdownReadInline.mention` with accent foreground + tinted background pill, no `.underlineStyle`, and no `.link` URL attribute (non-tappable). | Unit test on `MarkdownReadView.buildAttributedString` / `buildNSAttributedString` and `MarkdownProseParser.parseReadBlocks` asserting `.mention` inline is emitted with zero `.link` / `NSAttributedString.Key.link` attributes while page links retain `.link`. |

## Project Structure

### Documentation (this feature)

```text
specs/044-member-mentions-filter/
├── plan.md              # This file
├── research.md          # Phase 0 research & architectural decisions
├── data-model.md        # Phase 1 data model & state separation
├── quickstart.md        # Phase 1 validation guide
├── contracts/
│   └── mentions-filter-contract.md
└── tasks.md             # Phase 2 output ($speckit-tasks)
```

### Source Code (repository root)

```text
apps/ios/Spiti/
├── WorkspaceMentions.swift        # NEW: single canonical member-mention parser (structured + plain @handle)
├── WorkspaceIndex.swift           # Pass roster to PageCache/Page; invalidate cache on roster signature change; @query search
├── TodosModel.swift               # Decouple assigned vs mentioned in WorkspacePageFilterMetadata & WorkspaceTodoItem; inherit page mentions
├── CalendarModel.swift            # Decouple assignedMemberIDs vs mentionedMemberIDs on WorkspaceCalendarItem
├── SavedViewModels.swift          # Add FilterField.mentions ("mentions") & standardFields entry
├── SavedViewEvaluator.swift       # Separate assignedMemberIDs & mentionedMemberIDs on EvalTarget; add evaluateMentionsRule
├── SavedViewFilterEditor.swift    # Add FilterBuilderCategory.mentions, mentionsPickerSection (native Form/List/Toggle), English summary
├── MarkdownProseParser.swift      # Add MarkdownReadInline.mention; parse & style structured + plain member mentions (non-tappable)
├── MarkdownReadView.swift         # Render .mention with styled pill/tint and no .link URL (non-tappable)
├── SegmentedProseTextView.swift   # Pass active roster into MarkdownProseStyler; keep member mentions non-tappable
└── WorkspaceStore.swift           # Pass active roster into WorkspaceIndex rebuilds

apps/ios/SpitiTests/
├── WorkspaceMentionsTests.swift   # NEW: parser, exclusion, roster-matching, & guardrail tests
├── SavedViewsTests.swift          # Mentions filter, strict Assigned decoupling, Todos inheritance, runtime UIKit hierarchy test
└── SegmentedEditorTests.swift     # Edit-mode & read-mode non-tappable mention styling tests

apps/backend/
├── src/control_socket.rs          # Include roster `members` in ControlRequest::SearchSnapshot JSON
├── scripts/build-search-engine.sh # Symlink WorkspaceMentions.swift into build/spiti-search
├── search-engine/main.swift       # Decode optional `members` and pass HouseholdRoster to WorkspaceIndex.build
└── tests/search_cli.py            # Add end-to-end CLI mentions & Assigned-decoupling tests
```

**Structure Decision**: Reuse the existing iOS/Mac Catalyst Swift app target (`apps/ios/Spiti`, regenerated via `xcodegen generate --spec apps/ios/project.yml` after adding `WorkspaceMentions.swift` and `WorkspaceMentionsTests.swift`) and the existing Rust daemon + Swift `spiti-search-engine` pairing (`apps/backend/`). No new targets, crates, or storage files are needed.

## Complexity Tracking

No Constitution violations. No extra abstractions or layers beyond the single canonical `WorkspaceMentions` parser mirroring `WorkspaceHashtags`.
