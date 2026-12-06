# UI & Interaction Contract: Markdown Outliner & Inline Expansion

**Feature**: `specs/009-markdown-outliner-navigation`  
**Date**: 2026-12-06

## 1. Visual Presentation (Borderless Markdown)

- **Canvas**: Plain `.systemBackground` scrolling canvas; zero list-row dividers/separators, zero list-cell background cards, zero swipe actions, zero *Also in this folder* section.
- **Typography & spacing**: Semantic Dynamic Type styles (`.title1`/`.title2`/`.title3` bold for headings, `.body` for paragraphs and lists, monospaced for code blocks) with tight natural Markdown document spacing (`top/bottom: 4–6pt` for list items, `3–4pt` for paragraphs).
- **Hierarchy cues**:
  - Indentation scales cleanly with `visualDepth` (`20pt` per level, capped gently on compact widths so deep trees remain readable).
  - Expanded child levels (`visualDepth > 0`) render subtle hairline vertical guide rails (`.separator` at low alpha) for instant depth orientation.
  - Linked list items display a leading disclosure chevron button (`chevron.right` collapsed / `chevron.down` expanded, 44pt accessible hit target) and link-tinted text.
  - Cyclic links display a quiet secondary badge (`"Already shown above"`) rather than recursing.

## 2. Gestures & Controls (iPhone Touch + Mac Pointer)

| User Action | Touch (iPhone / iPad) | Pointer / Keyboard (Mac) | VoiceOver / Accessibility |
|---|---|---|---|
| Edit plain bullet / prose | Tap text to type inline | Click text to type inline | Activate text field |
| Toggle checkbox | Tap checkbox circle (or row when unlinked & browsing) | Click checkbox circle | Activate checkbox / custom action `"Mark complete"` / `"Mark incomplete"` |
| Expand / collapse linked note inline | Tap leading disclosure chevron | Click leading disclosure chevron | Activate disclosure button (`"Expand <title>"` / `"Collapse <title>"`) or custom action |
| Open / zoom into linked note | Tap linked item text | Click linked item text | Activate link button (`"Opens linked note"`) |
| Promote unlinked item to linked note | Tap `Create linked note` on keyboard bar, or long-press → **Create linked note** / **Expand as linked note** | Right-click item → **Create linked note** / **Expand as linked note**, or keyboard bar button | Custom action `"Create linked note"` / `"Expand as linked note"` |
| Rename linked item label | Long-press → **Edit label** | Right-click → **Edit label** | Custom action `"Edit label"` |
| Indent / outdent plain bullet | Keyboard bar Indent / Outdent buttons | `Tab` / `Shift+Tab` / `Cmd+]` / `Cmd+[` or keyboard bar | Custom actions `"Indent"` / `"Outdent"` |
| Reorder list item / subtree | Long-press & drag list item vertically within same file | Click & drag list item vertically within same file | Custom actions `"Move up"` / `"Move down"` |

## 3. Multi-File Edit & Error Routing

- Editing any `OutlineNode` writes to `store.edit(node.ownerPath, text: ...)`.
- Promoting an unlinked item inline (via **Expand as linked note**) opens an expanded virtual empty child branch and promotes to a real `.md` file + Markdown link on first non-empty edit (or discards cleanly if left empty/collapsed).
- If any visible `ownerPath` has a save failure or external file conflict (`store.didFailSave(path)`), the top recovery banner surfaces for that file with Retry / Save a copy.
