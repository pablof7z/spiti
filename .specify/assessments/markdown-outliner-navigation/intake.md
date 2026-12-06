# Idea Intake: Markdown Outliner & Workflowy-Style Child Expansion

- **Slug**: markdown-outliner-navigation
- **Created**: 2026-12-06
- **Source**: pasted text (direct conversation in `household` workspace)
- **Type**: improvement

## Idea (as captured)

> let's make a change how navigation works.
>
> let's remove the native list views and let the lists just be normal markdown; this native lists experiments, with the swiping actions just doesn't seem to work.
>
> let's make sure we're still able to do dnd reordering of lists
> and that we have a way to create a linked note
>
> I also want this to work a bit like workflowy, where I can add items into a child file
>
> for example
>
> /path1.md
> ```
>   * child
>     * grandchild
>       *another level
>     * grandchild2
> ```
>
> this would save in /path1.md
> ```
>   * child
> ```
>
> and in /child/grandchild.md
> ```
> # grandchild
> * another level
> ```
>
> and then the rendering code can persist which child paths to auto-expand in its frontmatter, so that path1.md still shows the full expanded tree, even though path1.md only has `* child`
>
> obviusly this markup I'm putting as sample here doesn't include the markdown linking and whatnot.
>
> the idea is that I'll be able to easily create this deeply nested trees without a lot of navigating back and forth all the time and that I'll be able to easily have a deep view wherever it matters.
>
> Also, instead of the "Also in this folder"; whenever there is a file that is not linked in the README in this directory we simply add it to the bulletpoint list of the README; if there is no bulletpoint (or no README.md) we just append a bulletpoint list

## Restated

Replace the native list-cell and swipe-action block editor in Household Notes with normal Markdown lists that support drag-and-drop reordering, linked note creation, and Workflowy-style inline expansion and editing of linked child Markdown files (with expanded paths persisted in frontmatter). Replace the separate "Also in this folder" appendix by automatically appending unlinked sibling files to the directory's `README.md` bullet list.

## Origin & Context

- **Raised by**: Pablo Fernandez (project owner)
- **Trigger**: Direct hands-on testing of the Spec 006 native `UICollectionView` list-row and swipe-action editor on iPhone and Mac (Designed for iPad) showed the native list/swipe UX did not feel right and made building/viewing nested note trees require constant back-and-forth navigation.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: When authoring nested bullets inline, should every indented bullet automatically split into a new `.md` file, or should bullets stay plain Markdown until explicitly linked/promoted (with inline expansion/editing applying to linked child files)?]
- [NEEDS CLARIFICATION: In the example (`/path1.md` containing `* child` with `* grandchild` and `* another level`), what should live in `/child.md` vs. `/child/grandchild.md` vs. `/path1/child.md` — i.e., how do nested file paths map relative to `README.md` vs. leaf notes?]
- [NEEDS CLARIFICATION: What user interaction creates/promotes a linked note and opens/zooms into it once trailing swipe actions are removed (e.g., inline button/menu, keyboard toolbar action, tap chevron/bullet, or long-press)?]
- [NEEDS CLARIFICATION: Should frontmatter `expanded` state sync across all household devices and members in the shared `.md` file, or stay per-device, and how should it interact with existing frontmatter properties?]
- [NEEDS CLARIFICATION: When auto-appending unlinked files to `README.md`, how should concurrent multi-device sync avoid duplicate bullets, and what should happen if a user intentionally removes a link from `README.md` without deleting the file?]
- [NEEDS CLARIFICATION: How should drag-and-drop list reordering behave when dragging an item with nested children or across expanded child-file boundaries?]
