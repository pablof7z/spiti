# Validation · Markdown Editing and Note Properties

1. Install the locked backend dependencies in `apps/backend` under the project’s Node 24 runtime. Run `npm run typecheck` and `npm test`. Use a fresh temporary SQLite state directory.
2. Run `xcodegen generate --spec apps/ios/project.yml` from the repository root. Run the `HouseholdNotes` tests using XcodeBuildMCP on a dedicated iPhone simulator.
3. Run the `HouseholdNotesUIReview` scheme with synthetic data. Open a note, exercise Bold, Bulleted List, Checklist, and Mention from the keyboard toolbar, then inspect Properties, add and rename a text property, select a person, return to the note, and reopen it. Inspect the screenshots at standard and large type, light and dark. Exercise VoiceOver, hardware keyboard access, and iPad layout where available. [UI review guide](../../apps/ios/DESIGN.md#review-a-running-build)
4. On an isolated staging instance, use private operator-provisioned personal invites to set up two updated clients. Use `member-add NAME [DETAIL]` to create two same-name people and `invite-member ID` to issue personal invites. Issue a second invite for one member to represent a second device. Verify identity, local reopen, deprecated names, and denial for an installation without approval.
5. On two approved devices, disconnect, change body and properties independently, and reconnect in both orders. Repeat with competing values for a previously unset assignment. Expect both devices to converge, exactly one assignment, all independent work kept, and a recoverable original submission.
6. Verify in-app sharing uses a fresh unlinked credential and that no token or household content appears in service diagnostics. [Sharing contract](contracts/sharing.md)

## Local verification · 2026-12-05

- Node 24 typecheck and all 21 backend tests passed. The two-client HTTP cases include both assignment orders, independent body/property changes, receipt replay, and retained submissions.
- All 36 iOS unit tests passed on iPhone SE (3rd generation), iOS 26.5. The iOS app sources also type-checked against the iOS 17 simulator target.
- Inspected synthetic iPhone SE screenshots in Light with standard type and Dark at the largest accessibility text size. Exercised keyboard formatting, checklist toggling, duplicate-name mentions, creator and assignee display, custom property entry, Back, and offline reopen. The phone runs included a contrast audit of Properties.
- The accessibility-size results use the native menu for filtered mentions. The compact screen requires scrolling to reach custom properties. VoiceOver traversal and hardware keyboard operation still need a separate interactive check.
- The dedicated iPad simulator stalled during iOS data migration on two attempts. Repeat the iPad interaction after the simulator boots. The shared staging trial remains a release check.
