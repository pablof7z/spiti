# Idea Intake: Saved Search Views Replacing Fixed Navigation

- **Slug**: saved-search-views
- **Created**: 2026-12-13
- **Source**: pasted text
- **Type**: new-capability

## Idea (as captured)

> ok, I think we can remove the bottom toolbar from the iphone app and todo, calendar, contacts, and all that stuff from the sidebar. Those are just "Views" + Filters.
>
> So I think on search we should have a richer experience, that allows to filter by type, and to define/save/pin searches. For example a search could be "todo items that are not done assigned to me created in the past week or that are that have a due date within /projects/move-to-platy-gialos".
>
> it should support very sophisticated conditional structures like:
>
> type="todo" and status!="done" and assigned=(current_user or "unassigned") and path="/projects/move-to-platy-gialos" and (created_at<=TODAY - "7 days" or due>=TODAY + "7 days") and tags=["option1", "option2"], sort by due date descending, view as todo with "matching items counter" and "unread items indicator" and "nested"
>
> and then I can save that as a saved search and maybe even pin it
>
> * path is always "starting with", so /path1 matches /path1.md and /path1/path2
> * key=["1", "2"] is equal to (key="1" or key="2"), so for example (tags=["1", "2"] and tags!=["3", "4"]) would match antything tagged either 1 or 2 but that doesn't have 3 nor 4.
> * view as todo determines what is used to render the item, defaults to note, options are contact, todo, calendar. -- all these options imply a list, like "contact list", "todo list", "calendar list".
> * view's `with` operator allows views to include certain settings, for example "matching items counter' would show on the right side of the item in the sidebar a counter of how many items match this view, "unread items indicator" shows a little indicator on the sidebar when there are matching items that the user hasn't read, and "nested" would be an option to show the matchin items in a nested way such for example /path1.md having `# Path1\n\n[ ] item1` and /path1/item1.md having `[ ] item1.1` and /path1/item1/item1.1.2.md having `[ ] item1.1.2` could either be shown as:
>
> ```
> # Path1
>
> [ ] item1
>   [ ] item1.1
>     [ ] item1.2
> ```
>
> or instead of "nested" it could be "grouped" and it could show as
>
> ```
> # Path1
> [ ] item1
> [ ] item1.1
> [ ] item1.2
> ```
>
> or instead it could be "list" and it would just show as a list of views like
>
> ```
> * path1          3 >
> ```
>
> or for example a calendar view could maybe be shown as an agenda, or it could be shown as a just a monthly calendar view where clicking a date navigates to that day's items, and where clicking [+] would create a new note with the properly set date, etc etc
>
> these are just ideas, don't overfit to the pseudosyntax, and feel free to push back on requirmeents that might seem simple and dont add a ton of value but that would be super complex to implement.
>
> we need to remember that the UI is for non technical people so even though it can be powerful and expressive it shouldn't be a complex UI out of the gate; more like progressive disclosure type of UX. An agent should dedicate time to exploring what the right UX concept and path would accommodate the flexibility without overcomplicating it for casual users that just want to simply search for stuff tagged #marina. The complexity of the UX should be revealed as the needs for the sophistication of the search increase. (i.e. users shouldn't normally see a bunch of operators, OR statements, parenthesis unless they get to the point where it gets really complex).
>
> And wrt to removing views, these saved searches will be pinned in the sidebar, before "Pinned" as "Views", and for example for a todo list view it would grab all the items

## Restated

Replace the iPhone bottom tab bar and the hardcoded Todos, Calendar, and Contacts sidebar destinations with a unified Search and Saved Views model, where Views are saved, filtered searches rendered with a chosen layout (note, todo, calendar, or contact) and pinned in a "Views" section of the sidebar above "Pinned". The UI should use progressive disclosure so simple searches stay effortless for non-technical household members while supporting richer filter conditions, sorting, and view options when needed.

## Origin & Context

- **Raised by**: Pablo (project owner)
- **Trigger**: Observation that the iPhone bottom tab bar and hardcoded sidebar tabs (`Todos`, `Calendar`, `Contacts`) are conceptually just saved views with filters, and should be unified under a richer search experience.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Should saved Views be synced household-wide (shared by all members) or stored per-user / per-device, or support both?]
- [NEEDS CLARIFICATION: What default Views (if any) ship out of the box for a new or migrated household so existing Todos, Calendar, and Contacts workflows do not vanish?]
- [NEEDS CLARIFICATION: When the iPhone bottom tab bar is removed, how do users reach Search (1-tap top bar button, floating search button, or inside the sidebar drawer) and Agent?]
- [NEEDS CLARIFICATION: How does the filter model reconcile checkbox-based todos inside Markdown notes with note-level properties (`type`, `due`, `created_at`, `status`)?]
- [NEEDS CLARIFICATION: Where does `created_at` come from if notes do not currently store creation timestamps?]
- [NEEDS CLARIFICATION: Which conditional filter features (arbitrary nested `OR`/parentheses, negation lists, relative dates) actually earn their UX and implementation cost for non-technical household members?]
- [NEEDS CLARIFICATION: Which view-specific options (`matching items counter`, `unread items indicator`, `nested`/`grouped`/`list`, calendar agenda vs month + contextual `[+]`) belong in v1 vs later?]
