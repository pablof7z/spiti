# Problem Definition: In-App Web Links with Split Pane and Background Tab Modifiers

- **Slug**: in-app-web-links
- **Created**: 2026-12-15
- **Inputs used**: intake.md, research.md

## Problem Statement

When a Mac Spiti+ user clicks a web link inside a note, contact property, or Agent message, the app immediately hands off to an external browser and pulls focus out of the workspace—breaking side-by-side reading, research, and note-taking even though Spiti+ already supports tabs, split panes, and modifier+click workflows for internal notes.

## Affected Users & Stakeholders

- **Users**: Mac Spiti+ daily drivers (primarily Pablo) who store and reference external URLs in household notes, checklists, contacts, and Agent conversations while working in a multi-tab/split-pane workspace. [NEEDS CLARIFICATION: whether iPhone/iPad household members also want in-app web opening now or later]
- **Stakeholders**: Pablo Fernandez (product owner and primary decision maker).

## Goals

- Let users view `http`/`https` web links without leaving Spiti+, including side-by-side with notes in a split pane or queued in a background tab.
- Match Spiti+'s existing Mac modifier+click muscle memory so opening web links in a background tab or split pane feels identical to opening internal notes.
- Preserve a fast, one-action escape hatch to the user's default external browser when a site requires existing browser logins, extensions, or full browser features.
- Keep non-web URL schemes (`mailto:`, `tel:`, `sms:`, `spiti:`, etc.) and household data privacy boundaries intact.

## Non-Goals

- Replacing the user's primary web browser (no bookmarks manager, browser extensions, password-manager sync, ad-blocker engine, download manager, or developer tools).
- Sharing cookies or authenticated sessions with Safari, Brave, or Chrome (impossible for embedded views on macOS).
- Syncing open web tabs across household members or devices.
- Android support in this milestone.

## Success Metrics

- Opening any `http`/`https` link from a note, Agent message, or contact property into the active pane, a split pane, or a background tab takes a single click (with modifier) or one context-menu action (baseline: impossible in-app; always switches to external browser).
- Moving between a note pane and an open web pane—including closing, navigating back/forward, and opening the page in the external browser—works reliably without losing focus or breaking existing workspace shortcuts (qualitative, verified on Mac Catalyst).
- Non-`http(s)` links (`mailto:`, `tel:`, `spiti:`) and single-pane/note-only workflows show zero regressions (baseline: 100% pass).

## Cost of Inaction

Users continue bouncing between Spiti+ and an external browser window (or manually tiling OS windows) every time they follow a link in a household note, leaving the newly shipped tab and split-pane workspace incomplete for mixed note+web research workflows.

## Open Questions

- [NEEDS CLARIFICATION: What should an unmodified plain click on a web link do — open in-app (active pane) by default, or open in the external browser with in-app reserved for modifiers/context menu (or vice versa via a Settings toggle)?]
- [NEEDS CLARIFICATION: Is v1 Mac Catalyst only (matching `split-panes` v1), or should iPhone/iPad also open web links in-app (e.g., native Safari sheet)?]
- [NEEDS CLARIFICATION: Should open web tabs/panes persist across app restarts (lazy-loaded when focused), or clear when the app quits?]
- [NEEDS CLARIFICATION: Should links clicked inside an open web pane also support `⌘+Click` (background tab) and `⇧+Click` (split pane), and should `⌥+Click` open directly in the external browser?]
