# Problem Definition: Home Feed, Markdown CRM, Bottom Tab Bar, and Photo Attachments

- **Slug**: home-feed-crm-and-photos
- **Created**: 2026-12-07
- **Inputs used**: intake.md, research.md

## Problem Statement

Household members currently land directly on `/README.md` with no overview of what changed recently or what is due in the coming week, no structured Markdown way to track household people and contacts with searchable categories, no top-level navigation between app areas, and no way to capture or attach photos into documents.

## Affected Users & Stakeholders

- **Users**: Household members using Household Notes on iPhone, iPad, and Mac to organize shared notes, upcoming tasks, household contacts, and reference photos.
- **Stakeholders**: Pablo (product owner and household administrator) — decides product scope, file layout conventions, and sync trade-offs.

## Goals

- Give household members an immediate Home feed surfacing recently modified entries and upcoming items due within the next 7 days, plus a clear home for app-level utilities (Settings, Search).
- Provide a plain-Markdown people CRM (one `.md` file per person) supporting structured frontmatter key/value fields (such as phone), freeform Markdown notes, and `#hashtags` for categorization.
- Provide clean top-level navigation via a bottom tab bar where the Notes tab opens `/README.md` directly.
- Let household members take a photo with the camera or pick from the photo library and insert images directly into Markdown documents.
- Preserve plain, human-readable Markdown files as the source of truth per the Household Constitution.

## Non-Goals

- Building a sales pipeline, email marketing, automated outreach, or full Apple Contacts two-way sync.
- Replacing plain Markdown files with a proprietary database or hiding contact data inside opaque binary formats.
- Re-introducing Workflowy-style inline multi-file expansion or automatic `README.md` link rewriting.

## Success Metrics

- Opening the app shows both recently modified entries and items due within 7 days on the Home screen in under 1 second, and tapping any entry opens it directly (baseline: no Home screen or due-date view exists).
- Creating or editing a CRM person writes a clean `.md` file with readable YAML frontmatter key/values, Markdown body notes, and `#hashtags`, and filtering by hashtag returns matching contacts accurately (baseline: no CRM exists).
- Switching tabs to Notes opens `/README.md` directly with full single-surface Markdown editing (baseline: app opens directly into `/README.md` with no tab bar).
- Taking or choosing a photo inserts a standard Markdown image reference into the note and renders the image cleanly inline (baseline: no image capture/insertion exists).

## Cost of Inaction

Household members must keep contacts, due dates, and reference photos scattered across separate apps (Apple Contacts, Reminders, Photos) instead of one shared, plain-Markdown household workspace, and app-level controls like Search remain homeless after being removed from the root note toolbar.

## Open Questions

- [NEEDS CLARIFICATION: Where should CRM person files live (e.g. a dedicated `/people/` or `/crm/` folder vs. anywhere with `type: person` frontmatter)?]
- [NEEDS CLARIFICATION: What Markdown due-date syntax should the Home screen parse (e.g. inline `due:YYYY-MM-DD` on checklist/bullet items and optional frontmatter `due:`)?]
- [NEEDS CLARIFICATION: How should photos be stored and synced across devices (local/folder attachments first vs. extending peer sync for binary image blobs)?]
- [NEEDS CLARIFICATION: Should we ship this in two focused phases (Phase 1: Tab Bar + Home Feed + Markdown CRM; Phase 2: Photo Capture, Inline Rendering & Media Sync) or one combined release?]
