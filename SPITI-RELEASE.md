# Spiti+ release identity

- Display name: `Spiti+`
- App identifier: `app.pfer.spiti`
- Developer team: `456SHKPP26` (SANITY ISLAND LLC)
- App Store Connect ID: `6843984682`
- Apple SKU: `spiti-mas` (existing immutable record identifier)
- Xcode project: `apps/ios/Spiti.xcodeproj`
- Schemes: `Spiti`, `SpitiUIReview`
- Invite scheme: `spiti://invite`
- Universal links: `https://notes.f7z.io/invite`
- Deployment service: `spiti.service`

## Release transition

The Apple app record now uses the new identifier, with Associated Domains enabled.
Do not upload the previously exported IPA: it has the previous bundle identifier.
Generate a new provisioning profile and archive/export Spiti with the new identity.
The new bundle installs separately; existing installations must preserve/export any
unsynced work before removal and join their group using a fresh invite.

The invite landing page and `.well-known/apple-app-site-association` are deployed
on the existing host. The HTTPS hostname stays valid; the landing page opens
`spiti://invite`. The previous invite files are backed up on the host.

Before deploying `spiti.service`, stop the existing peer, take a verified backup
of its state and Markdown directory, migrate the service account, ownership,
state and installation paths to those in the new unit, and verify recovery
using the existing compatible peer binary. Do not initialize a fresh empty peer
or combine this identity rename with the outstanding peer storage-format upgrade.
Switch the Caddy root to the migrated deployment, start one peer process, and
verify both existing notes and invite delivery before retiring the old unit.
The live host has not been changed by this patch.

`HouseholdRoster`, `.household.json`, stored member references, and the peer ALPN
are data/protocol vocabulary rather than product branding. They remain compatible
with existing notes and peers. Generic references to a household retain their meaning.

## Verification

XcodeGen project generation, simulator compilation and a signed device archive pass.
Simulator interaction and visual review remain outstanding.
