# Idea Intake: Markdown editing and document properties

- **Slug**: markdown-and-properties
- **Created**: 2026-12-05
- **Source**: Pasted text in the Household Notes workspace chat
- **Type**: new-capability

## Idea (as captured)

> I need simple markdown support like bulletpoints, checklists, bold, @ mentions (to mention someone in the group of users) review what's the iPhone-idiomatic way of putting a toolbar like this on screen. The app should also support frontmatter to add/edit key/value properties of any document, so we want a button at the topright toolbar for switching to a view where I can CRUD frontmatter properties of this document, properties should allow for freeform text keys and values, but some keys will be built-in with the proper UX, for example, "Created by:" (which gets auto-filled on note creation) which, like "Assigned to:" which instead of being freeform it would show a dropdown list of the users.

## Restated

Household Notes should support bulleted lists, checklists, bold text, and @mentions of household members, with a review of where iPhone apps place editing controls. Every document should have a top-right toolbar button that switches to a view for viewing, adding, editing, and deleting frontmatter properties, with freeform text keys and values, a built-in **Created by** field filled on note creation, and household-member selection for **Created by** and **Assigned to** where editing is allowed.

## Origin & Context

- **Raised by**: Pablo Fernández on 2026-12-05.
- **Trigger**: [NEEDS CLARIFICATION: What household workflow prompted the request?]
- **Existing flow**: A household member opens or creates a plain-text note and can keep writing offline. The proposal adds controls for formatting the note, mentioning a member, and inspecting or changing the open document's properties. [Collaborative iOS Notes spec](../../../specs/002-collaborative-ios-notes/spec.md) · [Native UI guide](../../../apps/ios/DESIGN.md)

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Where should formatting and mention controls appear while typing on iPhone, and how should they behave when the keyboard is hidden?]
- [NEEDS CLARIFICATION: How should Markdown appear while editing, and can a member check or uncheck an item directly?]
- [NEEDS CLARIFICATION: How does the app identify household members across devices, including duplicate names and an unavailable or stale offline member list? Should a mention notify its recipient?]
- [NEEDS CLARIFICATION: Can members change or remove **Created by** after creation? Can **Assigned to** be cleared or contain more than one person?]
- [NEEDS CLARIFICATION: How should existing notes with missing or pre-existing frontmatter open, and how should simultaneous changes to a property sync?]
