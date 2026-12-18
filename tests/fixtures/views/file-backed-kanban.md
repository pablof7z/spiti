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
            {"id":"not-now","title":"Not Now","color":"slate","startsFolded":true},
            {"id":"__maybe__","title":"Maybe?","color":"slate","startsFolded":true,"isFallback":true},
            {"id":"done","title":"Done","color":"green","filter":{"all":[["property:status","=","done"]]}}
        ]
    },
    "extensionData": {"a":true}
}
```