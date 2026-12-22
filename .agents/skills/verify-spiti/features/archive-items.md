# Archive items

Archiving a note sets `archived: true` in its frontmatter. Discovery hides that note and its descendants. Opening an exact archived path shows its content and the archive status. The parent note retains any authored links to archived targets.

## Sub-features

- Archive state follows the note's canonical logical ancestry.
- Discovery and recursive expansion consume active candidates.
- Exact archived opens retain the note content and restoring actions.

## How to get to it (user POV)

- Archive a non-root note through note actions, Properties, the Command Palette, or a link row's context menu. Verify its descendants disappear from the sidebar, Search, Views, Quick Open, suggestions, and automatic folder listings.
- Open the exact archived path. Verify the title and status show the archived state, then use Unarchive or open the outermost archived ancestor. Verify unarchiving restores the active descendants and existing links.
- Compare `spiti ls`, `spiti search`, and `spiti read PATH` in a disposable group. Prefix lists, queries, and recursive read expansion have active-only results. A direct archived read can return the requested note.
- Open the native Search and View filter editors. Check that the ordinary filters still work. Archived paths stay outside the candidate set for old Views with archive options.

## Driving it with verify-spiti

- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` and `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive archive-items --platform ios --config Debug`.
- Run the host `read_concurrency` Bazel suite and the Swift search engine's `ViewQueryTests.testCanonicalArchivedModesAndRecursiveInheritance`.
## Gotchas

- Root README protection, sibling-prefix safety, and the note's original Markdown links apply during archive and restore.
- A prefix or search result never grants an exact-path archive exception.
