---
name: spiti
description: Work in a Spiti+ workspace or explain how to organize one. Use when asked to find, create, link, update, move, or archive Spiti notes and work items, build a View, or share a note for review.
---

# Spiti+

## How the workspace works

- **Group and path.** A group is the scope for collaboration and lookup. Identify a target by group and logical path, such as `/projects/atlas/work`. A path can have both a page and children. It can also address a View or plugin surface. Use the paths Spiti returns and omit the storage extension `.md`.
- **Note and checklist.** Use a checklist entry for a small action. When an item needs its own context, evidence, status, or handoff, give it a child note and link it from the parent checklist. Link to durable project notes from journals and summaries when the details already have a home.
- **Properties and Views.** Use the body for context and properties for fields that people filter, sort, or use in automations. Reuse the group's property keys and values. A View applies a query and a layout to existing content, such as a project Kanban or an inline Todo View. Change the View to adjust which items it shows. Change a note's properties to update the item itself.
- **Archive.** Archiving takes a path and its descendants out of default Views while retaining the content and links. Before archiving a work item, read its full note and inspect its children. A finished checklist item or session can sit inside a project page that is still active.

## Work in the right group

Use the installed `spiti` CLI and its command help. Resolve the intended group with `spiti group list --json`, then pass `-g "$group"` on each workspace command. Confirm the target with a read before writing to an existing path. If the group is absent or ambiguous, resolve that before making changes.

```sh
spiti ls /projects/atlas -g "$group"
spiti read /projects/atlas/work -g "$group"
spiti read /projects/atlas/work --json --depth 2 -g "$group"
```

Use `search --text` for one-off discovery.

On Mac, use `spiti open PATH -g "$group"` when asked to show a path in the app, or add `--print-url` to return a link without opening it. Opening a missing path in the app starts a draft that is created on write.

## Turn findings into a work queue

1. Read the source and the destination project page. Look for an existing note for each finding. Give each new note a short summary and add evidence, tradeoffs, or open questions when they help someone act. Keep the source reference with the finding, including the transcript location when working from DigDig.
2. Link each child note from the existing checklist section. Use a status property if the project View filters on it. The checkbox on the parent and the status on the child are distinct fields.
3. Before editing a queue that dispatches work, check configured triggers with `spiti hook list`. Use `spiti edit` for a narrow update such as `--add` or `--replace`. Use `spiti prop list` and `prop set` for a property-only update against the revision you read. Use `spiti apply` for related edits across paths.

For example, add a child note and link it from the existing `## Queue` checklist on the work page. Use `spiti read /projects/atlas/work --json -g "$group"` to get the section ID. If the ID is `queue` and the child path is unused, save this patch as `patches.json`.

```json
{
  "/projects/atlas/work/release-handoff": {
    "content": "# Check release handoff\n\nRecord the release owner and where to verify delivery.\n\nSource: release review, finding 4.\n",
    "properties": {"status": "open"},
    "add_to": ["/projects/atlas/work/queue"]
  }
}
```

```sh
spiti apply patches.json --dry-run -g "$group"
spiti apply patches.json -g "$group"
spiti read /projects/atlas/work -g "$group"
spiti read /projects/atlas/work/release-handoff -g "$group"
```

Inspect the preview and each path's receipt. If a write is blocked or its result is unknown, reread the child and the parent checklist. Apply only the changes still needed. Keep operations in the same caller session when a command requires a prior read.

## Build a project View

Read a similar View if the group has one. Choose a path scope, filters, and layout. Save a draft query as `query.json` and run `spiti search --view query.json -g "$group"`. For example, show open notes under the Atlas work page with this query.

```json
{
  "viewAs": "notes",
  "where": {"all": [
    ["path", "under", "/projects/atlas/work"],
    ["property:status", "=", "open"]
  ]}
}
```

To save the View, use a note with `type: view` in its properties and the query in a `spiti-view` fenced block in its body. With the body in `view.md`, create the new View and run it by path.

```sh
spiti edit /projects/atlas/open-work --content-file view.md --prop type=view -g "$group"
spiti search --view /projects/atlas/open-work -g "$group"
```

Check one item that should appear and one that should be excluded. If an item is missing, check its path, property values, and archive state.

## Move or archive work

Preview a move with `spiti mv SRC DST --dry-run -g "$group"`. Then run the move to relocate the subtree and rewrite incoming links. Verify the destination and an affected link.

To archive a completed note, use the app's Archive action or set the boolean property with `spiti edit PATH --prop-json archived=true -g "$group"`. Use the View's Archived filter to check where it now appears.

## Hand off and verify

Return the group and the useful entry path or link. After an edit, reopen or reread the target and check the requested outcome. For a work queue, check the parent checklist, a child note, and the relevant View if the request depends on it. If the task calls for verifying delivery on another device, check the actual note or View there.

When asked to wait for feedback on a note, use `spiti watch PATH --timeout SECONDS -g "$group"`. It wakes once for a change at the path or below it and ignores edits attributed to agent sessions by default. Reread the note after it wakes to learn what changed.
