# Idea Intake: Archive Items (Recursive Soft-Hide)

- **Slug**: archive-items
- **Created**: 2026-12-15
- **Source**: pasted text + iOS screenshot (`Projects` link list with left-swipe showing red `Remove` action)
- **Type**: new-capability

## Idea (as captured)

> I want to ber able to archive items; which is for when I dont want to outright delete them but they should be skipped from things like listsings and search and filters in general (unless an explicit filter that says to include things archived); probably just a simple archived: true or something like that in the frontmatter? it's recursive so if I archive that last item instead of removing it here (so add a new "Archive" to the swipe action) the archive would apply to anything under that path

*Attached screenshot context*: Spiti+ iOS showing the `Projects` screen with three linked items (`Move to Platy Gialos`, `Building the House (Agios Panteleimon)`, `Temporary Training & Gym Space` with `planning` pill). Swiping left on `Temporary Training & Gym Space` currently reveals a single red `Remove` (trash) swipe action.

## Restated

Add a non-destructive archive state for items in Spiti+ so users can hide finished or inactive items—and everything nested under their path—from normal listings, search, and filters without deleting them, while still allowing explicit inclusion via a filter and triggering archive from row swipe actions (e.g., alongside `Remove`).

## Origin & Context

- **Raised by**: Pablo (product owner / primary user)
- **Trigger**: Swiping on a project item (`Temporary Training & Gym Space`) in Spiti+ iOS `Projects` view, where the only row swipe option is `Remove`, wanting to retire an item and its subtree without deleting it.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Which surfaces count as "listings, search, and filters in general" (e.g., sidebar tree, Markdown link lists, Search, Saved Views, Kanban, Todos, Calendar, Contacts, CLI `spiti ls`/`search`, Android)?]
- [NEEDS CLARIFICATION: How does recursive path-based archiving interact with individual notes, folder/index notes (`README.md` or `<folder>.md`), direct file paths, and child items that do not have `archived: true` in their own frontmatter?]
- [NEEDS CLARIFICATION: How does a user view, find, and unarchive an archived item later (e.g., an explicit archive filter/toggle in Search/Saved Views/lists, sidebar disclosure, or CLI flag)?]
- [NEEDS CLARIFICATION: When swiping "Archive" on a link row inside a note (like `Projects`), should the markdown link line in the parent note remain (and just be hidden when rendering) or be edited/removed?]
- [NEEDS CLARIFICATION: What happens to open tabs/panes, direct wikilink navigation, backlinks, and agent/CLI tools when targeting an archived note?]
- [NEEDS CLARIFICATION: Should archiving be represented solely via `archived: true` in YAML frontmatter (portable across plain Markdown, CLI, iOS, Android, and external editors), and what happens for non-Markdown items (images, PDFs, folders without an index note)?]
