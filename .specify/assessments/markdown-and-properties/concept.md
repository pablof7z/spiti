# Concept: Markdown editing and document properties

- **Slug**: markdown-and-properties
- **Created**: 2026-12-05
- **Recommended option**: An editing toolbar and a dedicated Properties screen

## Options

### Option A — Insert Markdown into the existing text editor

- **Sketch** — Add a compact insert/format control while typing and a per-note form for text properties. Leave formatting markers visible as the writer edits. Let members type names.
- **Appetite** — Small, as a time box for a limited first slice.
- **Trade-offs** — Offers fast entry and text property editing. The full request also needs usable checkboxes, reliable mentions, and household-member selection. [Intake](intake.md)
- **Rabbit holes** — Assigning meaning to typed names before the app can distinguish people.

### Option B — An editing toolbar and a dedicated Properties screen

- **Sketch** — When the note editor has focus, show a compact toolbar at the keyboard. Put **Bold** and **Bulleted list** under **Format (Aa)**, give **Checklist** its own action, and let typing **@** or tapping **Mention** bring up matching household members. Keep checkboxes tappable in the note. Put **Properties** at the top right of the note even when the keyboard is hidden. Open a standard pushed screen with a grouped form and normal Back navigation. Show text fields for custom keys and values and a native single-choice picker for people. [Apple Notes formatting](https://support.apple.com/en-ie/guide/iphone/iph1ac0b3a2/ios) · [SwiftUI keyboard placement](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard) · [Apple HIG toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
- **Appetite** — Medium, as a weeks-scale budget for a narrow feature. The member roster and property merge are the uncertain parts. Validate those early before committing to a schedule.
- **Trade-offs** — Puts text actions where the member is typing and keeps note properties reachable without starting an edit. One household member list serves mentions and both built-in fields. The approach must fit beside existing note actions and handle offline and simultaneous edits correctly. [Research](research.md#data--constraints)
- **Rabbit holes** — General rich-text editing, roster administration, a notification system, arbitrary YAML tooling, and a parallel editor for formatted text.

### Option C — Continue with plain-text conventions

- **Sketch** — Household members keep typing list markers, initials or names, and key/value lines. Use a shared convention if consistency becomes important.
- **Appetite** — Small.
- **Trade-offs** — Keeps writing and sync as they are today. Members must remember the conventions, and ambiguous names, interactive progress, and structured properties remain unresolved. [Problem definition](problem.md#cost-of-inaction)
- **Rabbit holes** — A growing manual convention that varies across notes and people.

## Recommendation

Choose Option B. It addresses all four requested editing actions and the requested top-right entry to per-document properties. The Properties screen should let members add, rename, edit, and delete custom rows. **Created by** should fill from the known current member on new notes. Offer a member picker to correct it, and let **Assigned to** pick one person or be cleared. Treat both as editable document metadata. Older notes with unknown authors stay unset until a member explicitly sets a creator. If membership data is unavailable, explain why the picker is unavailable and keep editing and creating notes possible. [Intake](intake.md) · [Problem success metrics](problem.md#success-metrics)

### iPhone interaction review

| Check | Finding and verification needed |
| --- | --- |
| Discoverability and available space | A single format control with a direct checklist action fits the documented Notes pattern. Keep visible and accessible names for Format, Checklist, Mention, and Properties. Inspect whether Properties, collaborators, and Done remain reachable on a compact phone before and after the keyboard appears. |
| Native navigation and control | Enter Properties from the open note and use normal Back to return to the same draft and reading position. A concise menu-style picker can show the current person in a grouped form. Verify the form on compact iPhone and in the iPad detail layout. |
| Error prevention and recovery | Make the difference between an offline local save and confirmed sync visible through the existing note status. Show a useful empty state for unavailable members, distinguish identical names, and expose a clear way to remove a property or undo a mistaken checkbox toggle. |
| Accessibility | Check safe areas, touch targets, VoiceOver traversal and names, hardware keyboard access, large Dynamic Type, and light and dark appearances on a running build. Preserve the existing text selection, composition, and Back behavior when opening or leaving Properties. |

The review covers the proposed interaction and existing source. Runtime HIG and usability scores are pending a review of the implemented flow. [Native UI review guide](../../../apps/ios/DESIGN.md#review-a-running-build) · [Research](research.md#prior-art)

## Out of Scope

- A full Markdown dialect, arbitrary rich-text formatting, and a second editing surface.
- Push notifications, reminders, multiple assignees, and membership administration beyond what is needed to choose a person reliably.
- Arbitrary nested or typed frontmatter editing. Preserve existing content the form cannot represent.

## Assumptions to Validate

- One optional assignee is sufficient. Mentions identify a person inside the note for the first release. Notification behavior is a separate choice.
- A household member can be linked to an installation without treating a local display name or live presence as identity. Known members remain selectable offline when available locally.
- Text keys and values round-trip safely, including punctuation and Unicode. Decide what to display for unsupported or malformed existing blocks and how to preserve them.
- Independent property and note-body edits survive. Simultaneous updates to a single field produce one valid value on both devices with recoverable prior work. Define precedence and recovery during specification.
