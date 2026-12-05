# Idea Research: Markdown editing and document properties

- **Slug**: markdown-and-properties
- **Created**: 2026-12-05
- **Evidence confidence (overall)**: medium. Direct product-owner demand, primary platform sources, code inspection, and a focused merge check. Household usage and the proposed interaction remain untested.

## Users & Demand

- **High, cited.** Pablo explicitly requested a small set of formatting actions, mentions of household members, and editable note properties. The request names creator and assignee as concrete fields. This is stated demand from one source. [Intake](intake.md)
- **High, cited.** The current product supports starting, editing, and reopening plain-text notes offline and syncing shared edits when service returns. That is the baseline for adding these capabilities. [Collaborative iOS Notes spec](../../../specs/002-collaborative-ios-notes/spec.md#user-story-1---write-a-note-offline-priority-p1)

## Prior Art

- **High, cited.** Apple Notes exposes text formatting and a direct checklist action while writing. Apple documents keyboard toolbar placement above the software keyboard and at the bottom of the screen with a hardware keyboard. Its toolbar guidance asks iPhone apps to reserve the main toolbar for essential actions. [Apple Notes formatting](https://support.apple.com/en-ie/guide/iphone/iph1ac0b3a2/ios) · [SwiftUI keyboard placement](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard) · [Apple HIG toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars)
- **High, cited.** Apple Notes mentions a shared-note participant by typing an at-sign and name. Apple Notes also notifies the participant. These are separate behaviors to evaluate for Household Notes. [Apple Notes collaboration](https://support.apple.com/guide/iphone/share-and-collaborate-iphe4d04f674/26/ios/26)
- **High, cited.** GitHub Flavored Markdown defines task-list markers and leaves checkbox interaction to the application. Jekyll is a precedent for optional YAML frontmatter with built-in and custom fields. Both offer compatible plain-text conventions for part of the request. [GFM task lists](https://github.github.com/gfm/#task-list-items-extension-) · [Jekyll frontmatter](https://github.com/jekyll/jekyll/blob/master/docs/_docs/front-matter.md)
- **High, cited.** The existing Household Notes design uses a focused editor, a trailing Done action, and a grouped form for Settings. The checked-out note detail already uses the trailing area for active collaborators and Done. These controls matter when fitting another document action. [Native UI guide](../../../apps/ios/DESIGN.md#patterns) · [NotesView.swift](../../../apps/ios/HouseholdNotes/NotesView.swift#L342)

## Market & Context

- **Medium, interpretation from cited sources.** Plain text can communicate a checklist or a person’s name manually. A native checklist and an explicit choice of household member address the repeated editing and ambiguity those conventions leave to the reader. Apple Notes demonstrates the familiar interaction. Frequency of the workaround in this household is unknown. [Intake](intake.md) · [Apple Notes formatting](https://support.apple.com/en-ie/guide/iphone/iph1ac0b3a2/ios)

## Data & Constraints

- **High, cited.** The editor wraps a UIKit text view with selection, composition, and collaborator overlays. The toolchain marks SwiftUI keyboard toolbar placement as available from iOS 15, and the project targets iOS 17. UIKit also documents a keyboard accessory on its text view. Rendering or changing text must preserve selection, undo, and collaborative editing behavior. API availability alone leaves the integration to verify. [Editor source](../../../apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift#L93) · [Project deployment target](../../../apps/ios/project.yml#L3) · [SwiftUI keyboard placement](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard) · [UIKit input accessory](https://developer.apple.com/documentation/uikit/uitextview/inputaccessoryview)
- **High, cited.** The pilot approves installations. The name is a local setting and live collaboration generates a new peer identifier at join. The reviewed paths have no persistent household-person roster for selecting one person across devices. A display name, approved installation, and live peer serve different purposes. [Pilot identity requirements](../../../specs/002-collaborative-ios-notes/spec.md#user-story-4---set-a-name-on-an-approved-device-priority-p2) · [Server schema](../../../apps/backend/src/db.ts#L12) · [Live join](../../../apps/backend/src/live.ts#L89)
- **High, cited.** The note list currently derives its title and preview from the first two nonblank text lines. A raw leading frontmatter block would show a delimiter or property as the title or preview if passed through this logic. [Note summary source](../../../apps/ios/HouseholdNotes/NoteSummary.swift#L30)
- **High, observed in a focused synthetic check.** Running the current merge function directly preserved an added frontmatter block and an independent body edit in both sync orders. It preserved distinct property additions in an existing block, but concurrent first-time additions of different values for **Assigned to** produced two rows with that same key. Concurrent changes to the same existing assignment selected the incoming value in the tested case. These were function-level checks using synthetic text. [Merge function](../../../apps/backend/src/merge.ts#L135) · [Current sync requirements](../../../specs/002-collaborative-ios-notes/spec.md#functional-requirements)

## Evidence Against the Idea

- **High, cited and observed.** The proposed people controls require a persistent roster, and the existing text merger can emit duplicate keys for a single-valued property. Formatting buttons alone would leave both gaps unresolved. [Server schema](../../../apps/backend/src/db.ts#L12) · [Merge check above](#data--constraints)
- **Medium, assumption.** More editing chrome could crowd a compact phone when the keyboard and collaborator indicators are visible. Household demand justifies exploring the requested controls. The effect on writing space and discoverability needs a running build. [Native UI guide](../../../apps/ios/DESIGN.md#review-a-running-build)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: What real household note best represents the workflow, and how frequently do members assign work in notes? No usage sample or second participant interview was available.]
- [NEEDS CLARIFICATION: How should a person be enrolled or linked to an installation, and how should a renamed or departed person appear?]
- [NEEDS CLARIFICATION: What frontmatter conventions already exist in household documents, including unsupported or malformed blocks?]
- [NEEDS CLARIFICATION: How do the controls fit on a compact iPhone and iPad at large Dynamic Type sizes and with a hardware keyboard? Apple Notes was unavailable on the review simulator. The iPhone precedent comes from Apple’s documentation.]

## Sources

- Apple first-party guidance, authorized by the workspace iOS review instructions, with public-peer validation for fetched pages. [Notes formatting](https://support.apple.com/en-ie/guide/iphone/iph1ac0b3a2/ios) · [Collaboration](https://support.apple.com/guide/iphone/share-and-collaborate-iphe4d04f674/26/ios/26) (host support.apple.com, policy confirmed by workspace instructions)
- Apple developer guidance and SDK, with public-peer validation for fetched documentation and availability checked in the installed SDK. [HIG toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars) · [SwiftUI keyboard placement](https://developer.apple.com/documentation/swiftui/toolbaritemplacement/keyboard) · [UIKit input accessory](https://developer.apple.com/documentation/uikit/uitextview/inputaccessoryview) (host developer.apple.com, policy confirmed by workspace instructions)
- GFM publisher specification, independently identified as the canonical source for the requested Markdown convention and fetched at a validated public peer. [Spec](https://github.github.com/gfm/) (host github.github.com, policy first-party standards source for requested Markdown review)
- Jekyll repository documentation fetched at a validated public peer. [Frontmatter](https://github.com/jekyll/jekyll/blob/master/docs/_docs/front-matter.md) (host github.com, policy allowlisted)
