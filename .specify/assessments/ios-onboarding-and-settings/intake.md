# Idea Intake: Spiti+ iOS Onboarding & Settings Redesign

- **Slug**: ios-onboarding-and-settings
- **Created**: 2026-12-07
- **Source**: pasted text + 3 reference screenshots (Telegram iOS Settings, iOS System Settings, current Spiti+ iOS Settings sheet)
- **Type**: improvement

## Idea (as captured)

> if there is no group linked the app should go through a nicely done onboarding UX (I don't mean a bunch of explanations, I mean that the onboarding UX should show a dedicated, nicely done screen that allows the user to create and/or join a group.
>
> and remove from settings the create a group
>
> and the group membership should be also rethough; right now it has this "Invite someon" which is pretty lame; a "Members" part of the Settings > Group > Members would make a lot more sense. Follow best practices for the settings. Right now this Settings sheet is very very shitty. Including the Display Name and all that.
>
> and remove the "Notes folder" in settings on the iOS app.
>
> I mean compare the settings of telegram or ios  with how the app looks

**Visual references attached by the user** (personal contact details omitted):
1. **Telegram iOS Settings**: Centered circular avatar, bold display name, secondary metadata line, top-bar action buttons (QR, Search, Edit), and inset grouped sections with colored rounded-square icons, disclosure chevrons, and trailing counts (e.g. `Devices  7 >`).
2. **iOS System Settings**: Large title (`Settings`), top hero card combining the user's profile row (avatar + bold name + subtitle + chevron) and a `Family` group row (overlapping member avatars + chevron), followed by inset grouped rows with colored rounded-square icons and trailing status values.
3. **Current Spiti+ iOS Settings sheet**: Modal sheet with inline `Settings` title and `Done` button, a `Household` section with only `Invite someone >` and red `Unlink This iPhone`, a `Notes folder` section (`App storage` / `Choose folder...`), and a `Display name` section containing a bare text field (`Pablo (iPhone)`) at the bottom.

## Restated

When no household group is linked, Spiti+ should present a dedicated, uncluttered onboarding screen focused on creating or joining a group instead of hiding group creation inside Settings. The Settings experience itself should be redesigned around native iOS / Telegram-grade visual hierarchy and information architecture: removing `Create a Group` and (on iOS) `Notes folder`, elevating profile/display-name editing out of a bare bottom field, and replacing the flat `Invite someone` row with a proper `Settings > Group > Members` flow.

## Origin & Context

- **Raised by**: Project owner (Pablo)
- **Trigger**: Direct visual comparison of the live Spiti+ iOS Settings sheet (post-TestFlight / Spec 008 phone-created groups build) against Telegram iOS and Apple's native iOS Settings app.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: When a user unlinks an existing device that already has notes, should the app drop them straight into the onboarding screen (with or without a way to view their private offline copy), or should offline-only private usage remain accessible after unlinking per Spec 008?]
- [NEEDS CLARIFICATION: On Mac Catalyst / macOS (`isRunningOnMac`), should `Notes folder` stay available in Settings for local folder sync/Obsidian workflows while being removed strictly on iOS (iPhone/iPad)?]
- [NEEDS CLARIFICATION: Within `Settings > Group > Members`, should members be read-only + invite-new-member first, or should it also support member/device removal (revocation) and showing headless folder peers such as Kind2?]
- [NEEDS CLARIFICATION: Should editing your display name in Settings update the shared group roster (`.household.json`) so other members and `@mentions` see the new name, or remain device-local?]
- [NEEDS CLARIFICATION: Should Settings stay a modal sheet reachable from the top toolbar / `⌘,`, or change its entry point?]
