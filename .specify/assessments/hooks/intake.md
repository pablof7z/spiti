# Idea Intake: Spiti+ Hooks

- **Slug**: hooks
- **Created**: 2026-12-15
- **Source**: Spiti+ Personal group — `projects/spiti/ideas/hooks.md`
- **Type**: new-capability

## Idea (as captured)

> # Hooks
>
> What if we have like hooks, so for example after editing a file a hoolk can be triggered that does something. Mosaico could be integrated such that whenever I reply to a plan file or to something that is supposed to trigger some action from an agent, a mosaico command gets invoked by the Spiti+ hook, and then the user action → agent action connection is done.

## Restated

Add an event-driven hook system to Spiti+ that triggers configured local actions when notes are created, edited, or deleted—enabling workflows such as invoking a Mosaico command automatically when a user replies to a plan or review note so the corresponding agent acts on it.

## Origin & Context

- **Raised by**: Pablo
- **Trigger**: Personal note added in `projects/spiti/ideas/hooks.md` seeking a direct, automatic bridge from editing/replying in Spiti+ (on iPhone, iPad, or Mac) to triggering agent actions via Mosaico.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Should hooks run in `spiti daemon` (so edits made on iPhone/iPad/Mac all trigger hooks once synced to the always-on Mac daemon) or inside the iOS/Mac app?]
- [NEEDS CLARIFICATION: How do we prevent infinite agent↔hook feedback loops when an agent edits the same note via `spiti edit`?]
- [NEEDS CLARIFICATION: How should live typing bursts over Iroh P2P be debounced so a hook fires once after a reply is finished rather than on every keystroke?]
- [NEEDS CLARIFICATION: How are hooks configured, inspected, paused, and verified safely without leaking private note contents or enabling shell injection?]
