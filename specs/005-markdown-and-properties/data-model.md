# Data Model · Markdown Editing and Note Properties

| Field | Constraints and lifecycle |
| --- | --- |
| `Note.document` | Existing whole Markdown string. Its independently editable body and optional prefix travel together in the checkpoint, mutations, live revisions, and receipts. Old notes decode without migration. |
| `Property.key` | Nonblank single-line text. Identity is NFC, trim, lowercase. The form reserves normalized Created by and Assigned to. |
| `Property.value` | One text scalar, including empty and multiline text. Person properties use a stable member reference with a human-readable label. Opaque unsupported rows keep their original spelling. |
| `HouseholdMember.id` | Stable UUID. Survives display changes and device replacement. |
| `HouseholdMember.name` | Nonblank display name. |
| `HouseholdMember.detail` | Optional name disambiguator. Fall back to an identifier suffix where names collide. |
| `HouseholdMember.active` | Boolean. Inactive members remain readable in saved documents and are excluded from new choices after refresh. |
| `Installation.memberID` | Optional link to a household member. Links are operator-provisioned and scoped to new installation credentials. Multiple installations may link to the same person. |
| `Roster.currentMemberID` | Member linked to the authenticated installation, or null if unlinked or inactive. Persist the last received roster alongside the local checkpoint. |
| `Mention.reference` | A readable Markdown link carrying a label and stable member UUID. Choosing a member creates a reference. Unrelated @ text remains ordinary text. |
| `Receipt.submittedBody` | Original complete submission retained by the existing receipt and recovery path. |
