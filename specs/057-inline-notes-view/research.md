# Research: Inline Notes View Widget

## View evaluation and Markdown

The existing `InlineViewBlockSpec.resolve(in:hostPath:)` implements standalone defaults, relative base references, one-level inheritance, and filter conjunction. The current restriction is in how `SegmentedInlineViewSection` presents the result and which sources its editor offers. Keep the existing parser and storage contract. Use `WorkspaceStore.evaluateView` for the inline result and preview count so sorting, hidden paths, archive mode, metadata, and the household roster retain their ordinary View semantics.

An inline block can hold evaluation and presentation state separately. The existing Todo outline stays on its current dependency policy. Standalone Views, inline Notes, and the editing preview share one store-owned identity for the evaluator’s relevant workspace inputs, including metadata changes that can arrive independently of note text. List and Cards and expand/collapse all show slices of the same ordered results. See [the data model](data-model.md).

## List and Cards

Standalone View as Notes already constructs `SegmentedLinkListSection`, which uses a self-sizing `UICollectionView` and native `UICollectionViewListCell` rows. Both surfaces will call one shared construction path for the existing item identity, icon, unread/status, link, and archive wiring. The View evaluator owns archive inclusion, so the renderer receives all evaluated rows. Cards use the existing `NotesCardGridView`, which switches to one column at accessibility text sizes.

## One editor and one destination

The inline editor already has an insert mode, a filter builder, a live count, and a raw JSON editor. Extend that form to offer Notes and Todo presentations. Use the existing Notes and Todo layout models, and reuse `SortSpec` and its custom property menu. Default a new insert to **Custom Notes Query** since the requested outcome is a criteria-based list of note links.

Route both insert entry points to the initiating document editor and use its existing Markdown insertion transaction. A stable document target and a session-owned selection anchor keep a confirmation from landing in the wrong pane or at a different caret position. The session validates editability and anchor validity at commit. Explicit undo intent replaces fence inspection. Cancel and invalidated requests preserve the original document, and Undo covers a completed insertion. The separate Kanban command uses the same delivery boundary. Its overflow item is outside this flow.

## Native controls

The sheet design uses the existing modal form pattern with standard Cancel and Insert or Save controls. SwiftUI’s sheet binds presentation to editor state and adapts on compact devices. The form uses native menus and pickers. Verify real UIKit list cells and sheet presentation with a hosted runtime test. For controls implemented entirely by SwiftUI, verify the hosted accessibility element and exercise its interaction without relying on private UIKit backing classes. [Apple HIG for sheets](https://developer.apple.com/design/human-interface-guidelines/sheets), [SwiftUI sheet](https://developer.apple.com/documentation/swiftui/view/sheet(ispresented:ondismiss:content:)), [SwiftUI Menu](https://developer.apple.com/documentation/swiftui/menu), [UIHostingController](https://developer.apple.com/documentation/swiftui/uihostingcontroller).
