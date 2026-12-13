# Problem Definition: Multi-Device Member Identity and Device Linking

- **Slug**: multi-device-member-identity
- **Created**: 2026-12-13
- **Inputs used**: intake.md | research.md

## Problem Statement

A household member who uses Spiti+ on more than one personal device (such as an iPhone, iPad, and Mac) currently has to join each household group separately on each device, which creates a distinct duplicate member entry per device in every group. This clutters member lists and mentions, splits edit history and unseen-change tracking across fake duplicate people, and forces repetitive per-group onboarding every time a user sets up another device.

## Affected Users & Stakeholders

- **Users**: Household members using Spiti+ across two or more personal devices — must repeat group joining for every group on every new device, and appear as multiple people in rosters, mentions, and edit history.
- **Users**: Other household members in shared groups — see confusing duplicate entries for the same person in member lists, `@mention` pickers, and change history.
- **Stakeholders**: Project owner (Pablo) — wants one person to map to N linked devices, a single Settings flow to add a new device across all joined groups, and clear separation between member identity and devices in group settings.

## Goals

- A person using multiple personal devices appears as a single member identity across every group they belong to, including in member lists, `@mentions`, edit attribution, unseen-change tracking, and household agent access.
- Adding a new personal device from Settings links that device into all of the user's joined groups in one continuous flow rather than repeating invites per group.
- Group settings make the distinction between a member (the person) and their linked devices understandable and inspectable.
- Multi-device linking preserves Spiti+'s peer-owned, offline-capable privacy model without introducing a central account server.

## Non-Goals

- Building a central cloud account, login system, or password-based identity provider.
- Changing Spiti+'s flat peer-owned household permission model (no role-based admin hierarchy).
- Running continuous background synchronization for inactive groups during ordinary app use.
- Automatic migration of third-party external bots or headless folder peers into personal device lists.

## Success Metrics

- A user belonging to M groups (for example, 3 groups) can link a second device in 1 pairing flow from Settings instead of M separate invite-and-join flows (baseline: M separate flows).
- After linking a second device, every joined group shows 1 member entry for that person instead of 2, with edits from either device attributed to the same person and not flagged as unseen remote changes on the other device (baseline: 2 duplicate member entries per group).
- Zero data loss or corruption to existing groups if linking is canceled or fails partway through (baseline: N/A, new capability).
- Qualitative: A household member inspecting Group Settings can tell which devices belong to which person without reading raw cryptographic identifiers.

## Cost of Inaction

Every additional device a household member adopts multiplies duplicate entries across every group they belong to. Because groups have no in-app member merge or removal today, duplicate names accumulate permanently in rosters and `@mentions`, and adding a new laptop or tablet becomes increasingly tedious as users join more households.

## Open Questions

- [NEEDS CLARIFICATION: Is one-time linking of all currently joined groups sufficient for v1 (with later groups joined normally or via another device link), or must future groups created on one device sync automatically to linked devices?]
- [NEEDS CLARIFICATION: Should v1 include revoking a single lost device from Group Settings, merging already-duplicated members from earlier joins, or defer one/both to a follow-up?]
- [NEEDS CLARIFICATION: Must "Add Device" work asynchronously via a link pasted when the issuing device is closed, or is a live both-devices-open pairing flow acceptable?]
- [NEEDS CLARIFICATION: When both of a user's devices have the same note open, should the other device be hidden from live collaborator cursors or shown?]
