# Idea Intake: Multi-Device Member Identity and Device Linking

- **Slug**: multi-device-member-identity
- **Created**: 2026-12-13
- **Source**: pasted text (user prompt in session)
- **Type**: new-capability

## Idea (as captured)

> the same person might have multiple devices, so instead of having to join multiple times from different devices and showing up as different people I should be able to say that member Pablo is these n list of devices. They all show up as Pablo.
>
> so from settings I'd need a way to add a device; which behaves as creating an invite for all the groups I'm a member of.
>
> I guess that would mean we need in the group's settings some way of differentiating "identity" from "device id"?

## Restated

A household member who uses Spiti+ on multiple devices should appear as one person across every group rather than a separate member per device. From Settings, the user should be able to add another personal device in one flow that links it across all groups they belong to, with group settings reflecting the distinction between a member's identity and their linked devices.

## Origin & Context

- **Raised by**: Pablo (project owner)
- **Trigger**: Using Spiti+ on multiple personal devices (such as iPhone and Mac) currently requires issuing separate per-group invites that create duplicate member entries for the same person.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Should "Add Device" be a one-time bootstrap of currently joined groups, or should future groups created or joined on one device also sync automatically to linked devices?]
- [NEEDS CLARIFICATION: How should already-duplicated member entries (devices that joined separately before this feature) be handled: manual merge/reassignment in Group Settings, automatic migration, or out of scope for v1?]
- [NEEDS CLARIFICATION: Should users be able to see human-readable device labels (e.g., "Pablo's Mac") and revoke a single lost device without removing the member?]
- [NEEDS CLARIFICATION: What should happen when one of the user's groups is inactive or temporarily unreachable during a multi-group device link?]
- [NEEDS CLARIFICATION: Should a user's own other device appear as a live collaborator cursor/badge when both devices have the same note open?]
