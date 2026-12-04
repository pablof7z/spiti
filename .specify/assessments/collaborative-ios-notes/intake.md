# Idea Intake: Collaborative iOS Notes

- **Slug**: collaborative-ios-notes
- **Created**: 2026-12-04
- **Source**: Pasted text in the household repository
- **Type**: new-capability

## Idea (as captured)

> setup a very simple iOS app skeleton -- it will use a hardcoded API, so I need you to also setup the backend for that
>
> let's put them in apps/{ios,backend}
>
> the backend will be deployed to my kind2 server as an always-on so devices always have something to sync to/from.
>
> the ios app will behave like a note taking app; don't overcomplicate it, for now keep it very simple.
>
> the idea will be that there will be multiple ios clients collaborating on documents, using the web backend as the integration point; use whatever you think would be best, like crdt via loro.dev; we want to be able to have offline support with sync whenever the app goes back online and catches up.
>
> don't overengineer data models and whatnot since I will give you details later on how I want this stuff to actually work. For now KISS.
>
> Each device should allow choosing the display name of the user.

## Restated

Create a minimal note-taking app in `apps/ios` with a display name each device can set and a hardcoded API endpoint for the always-on web backend in `apps/backend` on kind2. Multiple iOS clients should be able to edit shared notes offline and sync their changes when they reconnect.

## Origin & Context

- **Raised by**: Pablo, on 2026-12-04.
- **Trigger**: A request for a minimal skeleton, with detailed product behavior and data models to follow.
- Loro was offered as an example of a CRDT option. The choice of sync mechanism was delegated.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: What note operations are part of the first skeleton?]
- [NEEDS CLARIFICATION: Which devices or users should have access to which notes, and is the chosen display name shown to collaborators?]
- [NEEDS CLARIFICATION: What should users see when two devices change the same part of a note while offline and then reconnect?]
- [NEEDS CLARIFICATION: Which kind2 API endpoint should the app embed, and how should devices reach it?]
