# Linked-note descriptions and hashtag colors

A household member scanning a note can learn what a linked item contains before opening it and recognize repeated tags by their stable colors.

- **FR-001** A list item containing a single local note link displays the target YAML `short-description` beside the visible link and `description` beneath it. The short description moves beneath the link if it cannot fit. Both display as plain text and the long description honors line breaks.
- **FR-002** Read from the active workspace's local index. Missing targets, blank or non-string values and invalid frontmatter contribute no description. Refresh the presentation when a target changes. Existing linked checklist body previews serve as the fallback when the long description is absent.
- **FR-003** Note hashtags use the existing deterministic Opensidian-compatible palette in light and dark appearances. The same normalized tag uses the same slot and `#hashtag1` and `#hashtag2` use different slots. A hashtag continues to whitespace, so `#status/plan` and `#status/needs-decision` are each styled, indexed and tapped as one tag.
- **FR-004** Preserve link navigation, Markdown source, offline rendering and the note's edit/lock behavior. Metadata appears as readable secondary content at accessibility sizes.

Acceptance uses an offline synthetic note with aliased wiki and Markdown links, repeated tags, missing and undescribed targets, and a multiline description. Open a link, return, and tap a hashtag to filter search.
