---

description: "Task list for In-App Web Links (Mac Split Panes & Background Tabs)"
---

# Tasks: In-App Web Links (Mac Split Panes & Background Tabs)

**Input**: Design documents from `/specs/045-in-app-web-links/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/web-link-routing.md`, `quickstart.md`

**Tests**: Included per `plan.md` (unit tests for URL validation, persistence, lazy pooling, modifier routing, and mandatory positive runtime UIKit hierarchy tests for every new native UI surface).

**Organization**: Tasks are grouped by user story (`US1`, `US2`, `US3`) to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (`US1`, `US2`, `US3`)
- Exact file paths are included in every task description.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure the feature branch/workspace is clean and baseline guardrails pass before modifying Swift sources.

- [X] T001 Verify baseline iOS/Mac guardrails pass before edits by running `python3 apps/ios/scripts/check-ios-guardrails.py` from repo root

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core URL validation, workspace selection/pane state models, and link-open mode enum required by all three user stories.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T002 [P] Add strict `WorkspacePath.webURL(from:)` (`http`/`https` with non-empty host only, rejecting `file:`, `mailto:`, `tel:`, `sms:`, `spiti:`, `javascript:`, `data:`) per `data-model.md` (`WorkspaceSidebarSelection.web`) and `contracts/web-link-routing.md` in `apps/ios/Spiti/WorkspacePath.swift`
- [X] T003 [P] Extend `WorkspaceLinkOpenMode` with `.backgroundTab` and `.externalBrowser` and add `@Entry var workspaceOpenWebLink` environment action per `contracts/web-link-routing.md` in `apps/ios/Spiti/MarkdownReadView.swift`
- [X] T004 Add `case web(url: String)` (with `isWeb` helper and `activeNotePath == nil`) to `WorkspaceSidebarSelection` per `data-model.md` (`WorkspaceSidebarSelection.web`) in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T005 Add `webTitle: String? = nil` (cleared on non-web navigation) and web `displayTitle(using:)` resolution to `WorkspacePaneState` per `data-model.md` (`WorkspacePaneState.webTitle`, `WorkspacePaneState.selection`) in `apps/ios/Spiti/WorkspaceLayoutModels.swift`
- [X] T006 Update `WorkspaceLayoutController` with `updateWebPane(id:url:title:)` (debounced persist), pane-eviction notification callback for closed panes/tabs, and single-web-pane close fallback to `.home` in `apps/ios/Spiti/WorkspaceLayoutController.swift`

**Checkpoint**: Foundation ready — `.web(url:)` is a first-class workspace destination and strict web URL validation is in place.

---

## Phase 3: User Story 1 - Open Web Links in a Background Tab or Split Pane via Key+Click Modifiers (Priority: P1) 🎯 MVP

**Goal**: Plain clicks on `http`/`https` links from notes, contact properties, and Agent messages continue opening in the external default browser, while `⌘+Click` opens an in-app background tab, `⇧+Click` opens a vertical split pane right (falling back to a foreground tab if no room), and right-click context menus offer Split Right, Split Below, New Tab, and Open in Default Browser.

**Independent Test**: Plain-click an `https://` link in a note, contact property, and Agent message (opens external browser without layout change); `⌘+Click` opens a background tab to the right without moving focus; `⇧+Click` opens a vertical split pane right; right-click in read mode or on a contact URL offers all 4 menu actions; `mailto:`/`spiti:` links never open in-app.

### Implementation for User Story 1

- [X] T007 [P] [US1] Route external `http`/`https` link activations in `handleOpenLinkedTarget` through `MacKeyModifiers` (`⌘+Click` background tab, `⇧+Click` vertical split right, plain click external `openURL`) on Mac Catalyst in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T008 [P] [US1] Enable `UITextViewDelegate.menuConfigurationFor` for `http`/`https` links to show native `UIAction` items (**Open in Split Right**, **Open in Split Below**, **Open in New Tab**, **Open in Default Browser**) per `contracts/web-link-routing.md` in `apps/ios/Spiti/MarkdownReadView.swift`
- [X] T009 [P] [US1] Wire Mac Catalyst `MacKeyModifiers` routing (`⌘+Click`, `⇧+Click`, plain click external) and native SwiftUI `.contextMenu` with all 4 open modes on `.url` contact property buttons in `apps/ios/Spiti/NotePropertiesView.swift`
- [X] T010 [P] [US1] Wire Mac Catalyst `MacKeyModifiers` routing (`⌘+Click`, `⇧+Click`, plain click `.systemAction`) for `http`/`https` links in `AgentChatView` `OpenURLAction` in `apps/ios/Spiti/AgentChatView.swift`
- [X] T011 [US1] Implement `handleMacOpenWebLink(url:mode:sourcePaneID:)` (including `splitPane` minimum-size fallback to `createTab`) and inject `.environment(\.workspaceOpenWebLink, ...)` plus updated `workspaceOpenLinkInSplit` handlers across single-pane, multi-tab, and split-tree views in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T012 [US1] Create minimal `#if targetEnvironment(macCatalyst)` `WorkspaceWebPaneView` (`WKWebView` wrapped in `UIViewRepresentable`, isolated `WKWebsiteDataStore.default()`, `file:` blocked) and render it for `.web(url:)` in `macSplitLeafRootContent` in `apps/ios/Spiti/WorkspaceWebPaneView.swift` and `apps/ios/Spiti/WorkspaceSplitView.swift`

### Tests for User Story 1

- [X] T013 [P] [US1] Add unit tests for `WorkspacePath.webURL(from:)` allowlist/rejections, plain-click external routing, `⌘+Click` background tab, `⇧+Click` split-right + minimum-size fallback, and runtime UIKit hierarchy tests for `MarkdownReadView` `UIMenu` actions and `NotePropertiesView` `UIContextMenuInteraction` in `apps/ios/SpitiTests/WorkspaceWebLinkTests.swift`

**Checkpoint**: User Story 1 (MVP) is complete and independently testable — Mac users can open web links in background tabs, split panes, or via context menus while plain clicks stay external.

---

## Phase 4: User Story 2 - Browse and Control an Open Web Pane Inside the Workspace (Priority: P2)

**Goal**: Provide a single unified native web pane header (Back, Forward, Reload/Stop, host/title, Copy Link, Open in Browser, plus multi-pane split/close controls), in-page modifier+click (`⌘+Click`, `⇧+Click`, `⌥+Click`, `target="_blank"`), inline `ContentUnavailableView` error state, `"globe"` tab strip icon, and seamless workspace shortcut/focus integration.

**Independent Test**: Open a web link in a split pane alongside a note; navigate in-pane on plain click; use Back/Forward (`⌘[`/`⌘]`), Reload/Stop, Copy Link, and Open in Browser; trigger `⌘+Click` (background tab), `⇧+Click` (split right), `⌥+Click` (external browser), and `target="_blank"` (foreground tab) inside the web page; verify offline URL renders `ContentUnavailableView` with Retry and Open in Browser; verify `"globe"` icon and live title in the tab strip.

### Implementation for User Story 2

- [X] T014 [US2] Implement `WebPaneSession` KVO tracking (`currentURL`, `title`, `canGoBack`, `canGoForward`, `isLoading`, `estimatedProgress`, `loadError`), `WKNavigationDelegate` (`file:` block, non-HTTP OS handoff, in-page `⌘`/`⇧`/`⌥` modifier routing, error handling ignoring `NSURLErrorCancelled`), and `WKUIDelegate` (`target="_blank"` new tab) per `data-model.md` (`WebPaneSession.webView`, `WebPaneSession.currentURL`, `WebPaneSession.title`, `WebPaneSession.canGoBack`, `WebPaneSession.canGoForward`, `WebPaneSession.isLoading`, `WebPaneSession.estimatedProgress`, `WebPaneSession.loadError`) in `apps/ios/Spiti/WorkspaceWebPaneView.swift`
- [X] T015 [US2] Build the single unified native `.safeAreaBar(edge: .top, spacing: 0)` web header (Back, Forward, Reload/Stop, native `ProgressView(value:)`, title/host with URL `.help`, Copy Link via `UIPasteboard.general`, Open in Browser, and multi-pane split/close controls), click-to-focus gesture recognizer, and native `ContentUnavailableView` error overlay (**Retry**, **Open in Browser**) in `apps/ios/Spiti/WorkspaceWebPaneView.swift`
- [X] T016 [US2] Integrate `.web` panes into `WorkspaceSplitView`: render SF Symbol `"globe"` in tab strip items, suppress duplicate `macGenericPaneHeaderBar` for `.web` panes, wire `⌘[`/`⌘]` (`goBack`/`goForward`) to active `WKWebView` navigation before pane history fallback, and connect live URL/title callbacks to `WorkspaceLayoutController.updateWebPane` in `apps/ios/Spiti/WorkspaceSplitView.swift`

### Tests for User Story 2

- [X] T017 [P] [US2] Add unit and positive runtime UIKit hierarchy tests (mounting in `UIHostingController` + `UIWindow`) verifying live `WKWebView`, native header bar controls + `UIProgressView` (no custom material views), `ContentUnavailableView` error state, `WorkspaceTabStripCollectionView` `"globe"` cell, and in-page modifier/`target="_blank"`/`file:` policy decisions in `apps/ios/SpitiTests/WorkspaceWebLinkTests.swift`

**Checkpoint**: User Stories 1 and 2 both work independently — open web panes behave like first-class Mac workspace panes with full controls, error recovery, and keyboard shortcuts.

---

## Phase 5: User Story 3 - Persist Open Web Tabs and Panes Across App Launches (Priority: P3)

**Goal**: Persist open web tabs and split panes (last navigated `http`/`https` URL and last known title) locally per household group in `WorkspaceLayoutSnapshot` and lazy-load background web tabs only when selected via `WorkspaceWebViewPool`.

**Independent Test**: Create a layout with an active note tab, a split tab (note + web), and a background web tab; quit and relaunch Spiti+ into the same group; verify tab order, split ratio, and titles/hosts restore immediately, active web pane loads, and background web tab does not instantiate a `WKWebView` or load until selected; verify switching groups restores independent layouts.

### Implementation for User Story 3

- [X] T018 [US3] Add `case web(url: String, title: String?)` to `PersistedPaneSelection` with backward-compatible v1 Codable encoding/decoding and `.home` fallback for invalid URLs, keeping `WorkspaceLayoutSnapshot.currentVersion == 1` per `data-model.md` (`PersistedPaneSelection.web`, `WorkspaceLayoutSnapshot.currentVersion`) in `apps/ios/Spiti/WorkspaceLayoutModels.swift`
- [X] T019 [US3] Implement `@MainActor` `WorkspaceWebViewPool` (`entries` keyed by `pane.id`, `accessOrder` LRU eviction at cap 8 without evicting visible active-tab panes, explicit eviction on pane/tab close and group switch) per `data-model.md` (`WorkspaceWebViewPool.entries`, `WorkspaceWebViewPool.accessOrder`) in `apps/ios/Spiti/WorkspaceWebPaneView.swift`
- [X] T020 [US3] Connect `WorkspaceWebViewPool` lifecycle to `WorkspaceSplitView` and `WorkspaceLayoutController` (evict closed pane IDs on `closePane`/`closeTab`, clear pool on household group switch, and ensure inactive restored tabs never instantiate a `WKWebView` until focused) in `apps/ios/Spiti/WorkspaceSplitView.swift`

### Tests for User Story 3

- [X] T021 [P] [US3] Add `WorkspaceLayoutSnapshot` round-trip persistence tests for `.web(url:title:)`, backward-compatible decode of existing v1 snapshots, and invalid-URL fallback to `.home` in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`
- [X] T022 [P] [US3] Add `WorkspaceWebViewPool` unit tests verifying zero `WKWebView` creation for unmounted restored background tabs, reuse across tab switches, eviction on close/group switch, and LRU cap of 8 in `apps/ios/SpitiTests/WorkspaceWebLinkTests.swift`

**Checkpoint**: All three user stories are complete, persistent across launches, and lazy-loaded.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Regenerate Xcode project, run guardrails and test suites on Mac Catalyst + iOS build verification, and validate end-to-end against `quickstart.md`.

- [X] T023 Regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml` so new source/test files (`WorkspaceWebPaneView.swift`, `WorkspaceWebLinkTests.swift`) are synced
- [X] T024 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and fix any guardrail findings across `apps/ios/Spiti/`
- [X] T025 Run Mac Catalyst unit tests (`WorkspaceLayoutTests`, `WorkspaceWebLinkTests`) and verify iOS Simulator build compiles cleanly with zero Mac-only leakage per `specs/045-in-app-web-links/quickstart.md`
- [X] T026 Execute manual Mac Catalyst E2E validation checklist in `specs/045-in-app-web-links/quickstart.md` (plain click external, `⌘+Click` background tab, `⇧+Click` split pane, context menu, in-page browsing, offline error state, relaunch lazy persistence)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: Starts immediately (`T001`).
- **Phase 2 (Foundational)**: Depends on `T001`; BLOCKS all user stories (`T002`–`T006`).
- **Phase 3 (US1 — MVP)**: Depends on Phase 2 (`T007`–`T013`).
- **Phase 4 (US2 — Web Pane Controls & In-Page Routing)**: Depends on `T012` from US1 (`T014`–`T017`).
- **Phase 5 (US3 — Persistence & Lazy Pool)**: Depends on Phase 2 + `T012` (`T018`–`T022`); `T018` and `T021` can run in parallel with US2.
- **Phase 6 (Polish & Verification)**: Depends on all desired user stories (`T023`–`T026`).

### Parallel Opportunities

- **Foundational**: `T002` (`WorkspacePath.swift`) and `T003` (`MarkdownReadView.swift`) can run in parallel.
- **US1**: `T007` (`WorkspaceViews.swift`), `T008` (`MarkdownReadView.swift`), `T009` (`NotePropertiesView.swift`), and `T010` (`AgentChatView.swift`) touch four distinct files and can run in parallel.
- **US2 & US3**: `T018`/`T021` (persistence model + tests) can proceed in parallel with `T014`–`T017` (web pane session/header/tests).

---

## Parallel Example: User Story 1

```bash
# Link entry-point routing across four independent files can be implemented in parallel:
Task T007: "Route external http/https link activations in WorkspaceViews.swift"
Task T008: "Enable UITextViewDelegate context menu for http/https links in MarkdownReadView.swift"
Task T009: "Wire Mac modifier+click and .contextMenu on .url properties in NotePropertiesView.swift"
Task T010: "Wire Mac modifier+click for http/https links in AgentChatView.swift"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1 (`T001`) + Phase 2 (`T002`–`T006`).
2. Complete Phase 3 (`T007`–`T013`) + `T023`/`T024`.
3. **Validate MVP**: Plain clicks open externally, `⌘+Click` opens a background web tab, `⇧+Click` opens a vertical split web pane, and right-click menus work.

### Incremental Delivery

1. Foundation (`T001`–`T006`) → Selection & URL validation ready.
2. US1 (`T007`–`T013`) → Modifier+click & context-menu web opening (MVP).
3. US2 (`T014`–`T017`) → Unified native header, in-page modifiers, error state, `"globe"` tab icon, shortcuts.
4. US3 (`T018`–`T022`) → Persistent web tabs/panes + lazy `WorkspaceWebViewPool`.
5. Polish (`T023`–`T026`) → `xcodegen`, guardrails, Catalyst + iOS verification, E2E checklist.
