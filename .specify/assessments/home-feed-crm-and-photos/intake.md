# Idea Intake: Home Feed, Markdown CRM, Bottom Tab Bar, and Photo Attachments

- **Slug**: home-feed-crm-and-photos
- **Created**: 2026-12-07
- **Source**: pasted text
- **Type**: new-capability

## Idea (as captured)

> "we will have a CRM. CRM is also markdown-based. A list of of files where each file is a person in the CRM. Structure in the file would be like frontmatter k/v with typical keys like phone. It should be possible to use the editor to add notes in addition to the key/val, as well as hashtags to make it easy to categorize.
>
> The home screen of the app should be a feed of recently modified entries, as well as items in the notes that have a due-date within the next week.
>
> Then there will be a bottom tabbar to go to notes which would lead to the the `/README.md`.
>
> another thing; we want to be able to take/upload pictures and insert them into a document as well."

## Restated

Expand Household Notes from a single root-note workspace into a multi-tab household hub with a Home feed (recently modified entries + items due within 7 days), a Markdown-based people CRM (one `.md` file per person with frontmatter key/values, freeform notes, and hashtags), a Notes tab rooted at `/README.md`, and camera/photo-library image capture and insertion into Markdown documents.

## Origin & Context

- **Raised by**: Pablo (project owner)
- **Trigger**: Product direction shift after simplifying the notes editor to plain folders and Markdown files and removing Search/Settings clutter from the root note toolbar (earlier noting a future main screen will house app-level navigation and utility actions).

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Where do CRM person files live in the workspace folder (e.g., `/crm/` or `/people/`), and how are they distinguished from ordinary notes?]
- [NEEDS CLARIFICATION: What exact Markdown syntax represents a due date on a note item or document (e.g., inline `due:YYYY-MM-DD`, natural date tag, or frontmatter `due:`)?]
- [NEEDS CLARIFICATION: Should CRM hashtags live in the note body (`#plumber`), frontmatter (`tags:`), or both?]
- [NEEDS CLARIFICATION: How should inserted photos be stored and synced across household devices (binary files synced via peer blob transfer, external folder/iCloud only, or separate encrypted media)?]
- [NEEDS CLARIFICATION: What tabs belong in the bottom tab bar (e.g., Home, Notes, People/CRM, plus where do Settings and Search live)?]
