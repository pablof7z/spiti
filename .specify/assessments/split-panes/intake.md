# Idea Intake: Split Panes (Horizontal and Vertical)

- **Slug**: split-panes
- **Created**: 2026-12-14
- **Source**: pasted text
- **Type**: new-capability

## Idea (as captured)

> I want to be able to have split panes such that I can open different items, just like on iterm2 (horizontal and vertical panes)

## Restated

Allow users to split the workspace view into multiple horizontal and vertical panes—similar to iTerm2's split-pane model—so that different workspace items can be opened and viewed side by side or stacked at the same time.

## Origin & Context

- **Raised by**: Pablo (project owner)
- **Trigger**: Direct user request via `/speckit-assess-intake`

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Which platforms should support split panes — Mac Catalyst only, Mac + iPad, or also iPhone (compact)?]
- [NEEDS CLARIFICATION: Which "items" can be opened in a pane — only Markdown notes, or also Saved Views (Todos, Calendar, Contacts), Search, and Agent sessions?]
- [NEEDS CLARIFICATION: Should arbitrary recursive splits (iTerm2-style binary tree with horizontal + vertical nesting and resizable dividers) be supported, or is a simpler bounded layout (e.g., 2-up or flat grid) sufficient?]
- [NEEDS CLARIFICATION: How should sidebar clicks, Quick Open (`⌘O`), links inside notes, and Back/Forward history target the active (focused) pane vs. open a new split?]
- [NEEDS CLARIFICATION: What happens when the same note is open in two panes simultaneously (live sync between panes, read/edit mode independence, collaborator presence)?]
- [NEEDS CLARIFICATION: Should pane layouts persist across app restarts and/or per household group, or reset to a single pane?]
- [NEEDS CLARIFICATION: How do native toolbar items (breadcrumbs, Edit/Done, `[...]`, Search) behave when multiple panes share one window under Mac Catalyst / iPadOS HIG?]
