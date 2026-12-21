# Note selection

`spiti ls` returns active logical note paths, optionally filtered and sorted with the Notes View query model. Use creator, repeatable sort clauses, limit, typed rule input or a complete named/file View. An exact path read accepts an archived note while collection and recursive selection exclude it.

A single-result query read renders the captured revision of the selected note. It errors if the selection is empty or ambiguous. Invalid filters, named View configs or unavailable referenced properties are reported without returning accidental results.
