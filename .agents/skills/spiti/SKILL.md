---
name: spiti
description: Work in a Spiti+ workspace or explain how to organize one. Use when asked to find, create, link, update, move, or archive Spiti notes and work items, build a View, or share a note for review.
---

# Spiti+

## How the workspace works

- **Group and path.** A group is the scope for collaboration and lookup. Identify a target by group and logical path, such as `/projects/atlas/work`. A path can have both a page and children. It can also address a View or plugin surface. Use the paths Spiti returns and omit the storage extension `.md`.
- **Note and checklist.** Use a checklist entry for a small action. When an item needs its own context, evidence, status, or handoff, give it a child note and link it from the parent checklist. The parent stays scannable and the child carries the details. A child path and a link in its parent serve different purposes, so check both when organizing work. Link to durable project notes from journals and summaries when the details already have a home.
- **Properties and Views.** Body text carries the explanation. Properties hold structured fields that can be filtered, sorted, or used by automations. Reuse the group's property keys and values. A View applies a query and a layout to existing content, such as a project Kanban or an inline Todo View. Check whether a request changes the note's data or only where it appears.
- **Archive.** Archiving takes a path and its descendants out of default Views while retaining the content and links. Before archiving a work item, read its full note and inspect its children. A finished checklist item or session can sit inside a project page that is still active.

## Work in the right group

Use the installed `spiti` CLI and its command help. Resolve the intended group with `spiti group list --json`, then pass `-g "$group"` on each workspace command. Confirm the target with a read before writing to an existing path. If the group is absent or ambiguous, resolve that before making changes.

```sh
spiti ls /projects/atlas -g "$group"
spiti read /projects/atlas/work -g "$group"
spiti read /projects/atlas/work --json --depth 2 -g "$group"
spiti search --view /projects/atlas/open-work -g "$group"
```

Use `search --text` for one-off discovery. To reuse or diagnose a View, pass its logical path to `search --view`. When creating one, look for a similar View in the group. Try a query file with the intended scope, filters, and layout before saving the View. If a known note is missing from a result, check the path scope, property values, and archive filter.

On Mac, use `spiti open PATH -g "$group"` when asked to show a path in the app, or add `--print-url` to return a link without opening it. Opening a missing path in the app starts a draft that is created on write.

## Turn findings into a work queue

1. Read the source and the destination project page. Look for an existing note for each finding. Keep the source reference with the finding, including the transcript location when working from DigDig. Preserve unresolved decisions as such.
2. Put each substantial new item at a child path. Add a Markdown checklist link on the parent, for example `- [ ] [Check release handoff](/projects/atlas/work/release-handoff)`. Use a property for status if the project View filters on that property. The checklist checkbox and the note's status are distinct fields.
3. Use `spiti edit` for a narrow update such as `--add` or `--replace`. Use `spiti prop list` and `prop set` for a property-only update against the revision you read. Use `spiti apply` for related edits across paths. For queues that dispatch work, check configured triggers with `spiti hook list` before updating the path or its properties.

For example, if the project page already exists and the child path is unused, put these two patches in `patches.json`:

```json
{
  "/projects/atlas/work/release-handoff": {
    "content": "# Check release handoff\n\nRecord the release owner and where to verify delivery.\n",
    "properties": {"status": "open"}
  },
  "/projects/atlas/work": {
    "add": ["- [ ] [Check release handoff](/projects/atlas/work/release-handoff)"]
  }
}
```

```sh
spiti apply patches.json --dry-run -g "$group"
spiti apply patches.json -g "$group"
spiti read /projects/atlas/work -g "$group"
spiti read /projects/atlas/work/release-handoff -g "$group"
```

Inspect the preview and each path's receipt. If a guard reports a conflict or missing target, read the current state and reconcile the intended change. Keep read-and-edit operations in the same caller session when a command requires a prior read. For a structural move, use `spiti mv SRC DST --dry-run` with the group first, then use `mv` to move the subtree and rewrite incoming links. Verify the destination and an affected link after the move.

To archive a completed note, use the app's Archive action or set the boolean property with `spiti edit PATH --prop-json archived=true -g "$group"`. Use the View's Archived filter to check where it now appears.

## Hand off and verify

Return the group and the useful entry path or link. After an edit, reopen or reread the target and check the requested outcome. For a work queue, check the parent checklist, a child note, and the relevant View if the request depends on it. If the task calls for verifying delivery on another device, check the actual note or View there.

When asked to wait for feedback on a note, use `spiti watch PATH --timeout SECONDS -g "$group"`. It wakes once for a change at the path or below it and ignores edits attributed to agent sessions by default. Reread the note after it wakes to learn what changed.
