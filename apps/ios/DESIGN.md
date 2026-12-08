# Spiti+ interface

Make it quick for a household member to open or start a plain-text note and keep writing while offline. After writing, they should be able to tell whether their text was saved locally and whether sharing needs attention. Use the [feature spec](../../specs/002-collaborative-ios-notes/spec.md) for the editor baseline and the [peer sync quickstart](../../specs/007-peer-workspace-sync/quickstart.md) for device-to-device verification.

## Patterns

| Surface | Use |
| --- | --- |
| Home | Unified starting destination rooted at `/README.md` (3 top-level destinations: `Home`, `Contacts`, and non-modal `Search`; `⌘1` Home, `⌘2` Contacts, `⌘3`/`⌘K`/`⇧⌘F` Search). On compact iPhone, `Tab(role: .search)` places `Home` and `Contacts` in the left-side bottom tab bar with `Search` separated on the opposite (trailing) side; `Settings` sits leading on root while `[...]` Note Actions and `[+]` New Note sit trailing. On Mac/iPad sidebar, `Search` sits directly under `Contacts` and opens in the main detail pane (not a modal), followed by a `Pinned` section (when any items are pinned) right above the `Notes` tree. Supports Obsidian/Opensidian-style fenced Markdown widget blocks (`pinned`, `recent`, `due` with optional `limit`, `path`, `excludePinned`, `includeContacts`, `days`) rendered live inline inside `BlockNoteEditor` with an accessible Edit button for raw Markdown editing and an `[...]` → `Insert` menu. Suppresses automatic root directory cards on `/README.md` when a `recent` widget is present. All note opens stay inside Home's stack with predictable Back navigation. |
| Todos | Reached from any note via special inline Markdown links — unfiltered (`[[todo:|Open TODO view]]`) or pre-filtered (`[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`, supporting `path`, `tag`, `due`, `person`, `scope`, `q`, `sort`, and arbitrary YAML frontmatter `key=value` filters) — plus a quick `Todos` shortcut in empty `Search` for upgraded workspaces. Displays every non-empty unmarked checkbox across all workspace pages in an `.insetGrouped` `List` grouped by source page, with `.searchable`, wrapping `TagFlowLayout` quick-filter chips (including removable pills for link-applied path and frontmatter property filters), toolbar `Filter` and `Sort` menus, 44×44pt checkbox completion with a transient bottom `Undo` banner, and in-stack push navigation (`Page → Todos → Source Page`) so Back preserves active filters and sort order. |
| Contacts | A native `.insetGrouped` `List` backed by `/crm/*.md` with `#tag` filter chips and `.searchable`. Keep the top-right `[+]` toolbar control as a native `Menu(..., primaryAction:)` so tapping opens `New Contact` immediately while long-pressing reveals `Import from Contacts` (`CNContactPickerViewController`, zero address-book permission prompt, immediate save and navigation). Surface `Import from Contacts` in the empty state, inside `New Contact` (ensuring reachability at Accessibility Dynamic Type sizes where iOS's Large Content Viewer intercepts toolbar long-presses), and as a VoiceOver custom action on `[+]`. |
| Editor | A system text editor with standard selection, keyboard, auto-focus and subtle placeholder for newly created notes, visible `Done` dismissal while editing, and back navigation. Give the text the space and focus needed to start or resume writing. Report failed local saves with a high-contrast retry banner at the editor and keep the draft available. Show sharing problems when they affect the user's next step. Keep collaborator avatars bounded inside the toolbar and inline caret tags capped for accessibility sizes. |
| Outline Mode | Entered from a non-contact page's `[...]` (`Note Actions`) menu (`list.bullet.indent`). Replaces the page editor in-place (no modal) with the `.outline` editor showing the page and its recursively hydrated linked descendants as one neutral indented Markdown outline — zero status count banners and zero blue bullet tinting. Replaces toolbar chrome with leading `Cancel` (discard-guarded when edited), `Outline Mode` subtitle, and trailing `Done`; adds touch `Outdent` / `Indent` keyboard bar buttons plus hardware `Tab` / `Shift+Tab` / `⌘]` / `⌘[` and indent-preserving Return on continuation prose. Closing via `Done` atomically creates/updates Option A companion `.md` pages for every branch list item with indented content while keeping leaf items inline and preserving YAML frontmatter non-destructively. |
| Onboarding | A dedicated full-screen `NavigationStack` when no household group is linked (and on Mac when no local folder is active), presenting Spiti+ identity with concise framing and immediate `Create a Group` and `Join a Group` actions — no tutorial carousels or explanatory walls of text. Unlinking a device returns directly to Onboarding. |
| Settings | A modal sheet with `.insetGrouped` navigation (`Settings` large title + `Done`), led by a prominent Profile card (colored initials avatar + display name) drilling into `Profile` where edits update both local identity and the shared household roster. Follow with a colored-badge `Group` row showing member count, drilling into `Group` (`Members` + isolated bottom destructive `Unlink This [Device]`) and `Members` (sorted member list with `You` indicator and a top-right `[+]` toolbar button to `Invite Member`). Never put `Create a Group` in Settings, and keep `Notes Folder` strictly Mac-only. |
| Invites | A standard `Form` for joining and creating invites (`Invite Member`), with the navigation bar title and confirmation action. Use the system paste, copy, and sharing controls, surface clear feedback on invalid pasted links, expose generated QR codes to VoiceOver, and keep the link path usable when the camera is unavailable, restricted, or denied. Give errors a way forward. |

Use built-in SwiftUI layout, navigation, controls, and transitions before making custom ones. Prefer semantic text styles, SF Symbols with accessible names, system colors and materials, and platform spacing. Keep both appearances legible. Let content wrap or scroll at accessibility sizes and keep controls reachable above the keyboard and inside safe areas. Preserve system gestures, VoiceOver focus and reading order, and Reduce Motion behavior. Give each visible label a job. Use symbols for familiar actions and plain language for states and recovery.

For a new flow, name the user goal and sketch the shortest route through it before writing views. Compare the proposed pattern with a relevant Apple app, such as Notes for list-to-editor navigation or Settings for grouped controls. Check API availability against the iOS 17 deployment target. Record a custom pattern only when it solves a specific problem the platform controls leave open. [Apple HIG](https://developer.apple.com/design/human-interface-guidelines/) · [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) · [Typography](https://developer.apple.com/design/human-interface-guidelines/typography) · [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [SwiftUI](https://developer.apple.com/documentation/swiftui)

The repository includes Wondelai's UX Heuristics 1.6.0 and iOS HIG Design 1.5.1, pinned to the same upstream revision. [Upstream source and MIT license](https://github.com/wondelai/skills/tree/436074a61568d7805e94607bdedec4a73784a6da)

## Review a running build

From the repository root, use a dedicated simulator for review. Choose an installed compact iPhone and use its UUID. Include an iPad for changes that affect layout or navigation there.

```sh
xcodebuildmcp simulator list
xcodebuildmcp simulator test --scheme SpitiUIReview --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-ui-review
```

The review uses fresh local checkpoints and synthetic text. The standard tests exercise the workspace, linked notes, checklists, search, the welcome screen, and local save-failure recovery. The [phone-created groups checks](../../specs/008-phone-created-groups/quickstart.md) exercises the real invite and sync flows. Accessibility audits run on settled screens. The test saves screenshots in the printed `.xcresult`. Open the bundle in Xcode to inspect the screen captures and any audit findings, or export the attachments to an ignored directory. [Apple accessibility audits](https://developer.apple.com/documentation/accessibility/performing-accessibility-audits-for-your-app)

```sh
xcrun xcresulttool export attachments --path "$NOTES_XCRESULT" \
  --output-path build/notes-ui-review/attachments
```

For a changed flow, run the app and use its normal entry point. Capture a before and after screenshot when changing an existing layout. Inspect the screenshots beside the relevant HIG or system app pattern, checking hierarchy, obvious next actions, and how much of the screen is available for the task.

```sh
xcodebuildmcp simulator build-and-run --configuration Debug --simulator-id "$NOTES_SIMULATOR_ID"
xcodebuildmcp simulator screenshot --simulator-id "$NOTES_SIMULATOR_ID"
xcodebuildmcp ui-automation snapshot-ui --simulator-id "$NOTES_SIMULATOR_ID"
xcodebuildmcp simulator-management set-appearance --simulator-id "$NOTES_SIMULATOR_ID" --mode dark
xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size accessibility-extra-extra-extra-large
```

Recheck the changed flow in light and dark appearances and at a large accessibility text size. Rerun the automated review with those settings to capture the same screens. On a dedicated review simulator, restore the standard size with `xcrun simctl ui "$NOTES_SIMULATOR_ID" content_size large`. For changes involving navigation or input, exercise Back, dismissal, and the keyboard. For changed controls, check VoiceOver names, traversal, and activation.

For changes to how a household member performs a task, give a participant the goal and watch where they hesitate and whether they recognize success. Use an appropriate device for camera and permission flows. Use the verification guide for invite, pending, recovery, and confirmed sync behavior. Use only synthetic or explicitly approved data in captured evidence.
