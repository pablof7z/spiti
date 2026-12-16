---
type: view
icon: rectangle.split.3x1
color: mint
---
# Projects

```spiti-view
{
    "where": {"all":[["type","=","note"],["path","under","Projects"]]},
    "sort": "-updatedAt",
    "viewAs": "kanban",
    "archived": "include",
    "kanbanConfig": {
        "columns": [
            {"id":"not-now","title":"Not Now","color":"slate","startsFolded":1,"rules":[]},
            {"id":"done","title":"Done","color":"green","rules":[{"id":"done-status","key":"status","target":{"kind":"value","value":"done"}}]}
        ],
        "showMaybeColumn": 1,
        "maybeStartsFolded": 1
    },
    "extensionData": {"a":true}
}
```