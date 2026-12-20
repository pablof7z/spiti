# Android and iPhone parity

The mobile apps share Markdown, settings, assets and household membership. The parity runner builds both clients and verifies a live exchange between separate synthetic workspaces.

## Sub-features

- `android-app` exercises navigation, editor and widget input, views, household settings, Quick Actions and the Calendar Provider on a disposable Android emulator. It covers grouped Kanban children, untouched and edited note drafts from Quick Open and Quick Actions, editor focus, and exact HTTPS invite and pairing intent resolution.
- `view-wire` reads the same file-backed view definitions (including single-level `extends`) in Swift and Kotlin.
- Android’s launcher tests open Quick Open, Search, and Commands through one workspace overlay. The inline View test exercises an embedded checkbox and checks its source note. Capture both phone and expanded layouts when changing these surfaces.
- Logical note paths cover extensionless links, a folder’s lone README, and a README that coexists with a same-named sibling note. Check link opening, Quick Open, path filters and linked checklist details.
- `mobile-peer-exchange` compares exact notes, settings and assets after updates in both directions. iPhone authors a compound-sort View, Android edits its title, and iPhone checks the unchanged sort and unknown field. Each client pairs a fresh companion and checks memberships, synchronized edits and revocation.
- `mobile-app-exchange` opens the actual apps. iPhone creates a group and invites Android, Android reads the iPhone edit and creates an edited note, and the iPhone opens and reads the new note.

## How to get to it (user POV)

- Open a workspace from the Android drawer or iPhone sidebar. Use the Android launcher’s mode menu to switch between Quick Open, Search, and Commands. Open a file-backed View and choose Custom sort in the View options.
- Open a Calendar view and enable its device mirror through the view settings.
- Open Settings, then Devices, to link or revoke a companion device.

## Driving it with verify-spiti.sh

Preconditions:

- Fetch the pushed commit into a disposable worktree on `M1-laptop.local` and obtain the UUID of a disposable iPhone simulator there.
- Run `verify-spiti.sh doctor` after building the mobile peer package if the worktree has no package yet.

- Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive android-iphone-parity --simulator-id <UUID>` on M1. Check `revision.txt`, the Android log, iPhone fixtures, `exchange-passed`, and `app-exchange-passed` in the evidence directory.
- For Daylight, run `scripts/verify-cross-platform-sync.sh --daylight <USB-serial>` on M1. Record the model and Android API from the verified USB device, then observe launch and the flows relevant to the commit.

## Gotchas

- Android builds and tests run only on M1. The emulator and iPhone exchange use synthetic data and separate peer identities.
- The ordinary Android instrumentation task skips exchange tests that require an invitation. The two exchange steps supply separate synthetic invitations and check what each device receives.
- An emulator or debug intent does not establish a production HTTPS App Links association. Report it separately from launch and data exchange.
