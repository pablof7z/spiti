<!--
Sync Impact Report
Version change: 1.0.0 → 1.1.0
Modified principles: Verification on Real Workflows
Updated sections: Data and Environment Boundaries
Removed sections: None
Follow-up TODOs: None
-->

# Household Apps Constitution

## Core Principles

### I. Household Control

Each automation MUST define who can trigger it, which events can trigger it, what it may read or
change, where it may respond, and which actions require confirmation. The app MUST enforce those
rules before granting the agent access or applying an action. Chat messages and model output MUST
be treated as untrusted input. Ordinary conversation stays quiet unless it matches an explicitly
enabled workflow. The household MUST be able to pause automated actions.

### II. Privacy by Default

Each workflow MUST use the minimum household data needed for its purpose and document what it
collects, retains, and sends to external services, including model providers. External disclosure
of household data MUST be authorized for that workflow. Diagnostic logs MUST omit message bodies
and private record contents by default. Credentials MUST stay out of logs, version control, and
agent context.

### III. Clear App Ownership

Each app MUST define the household workflow it serves, the data it owns, and any access it grants
to other apps. Use the simplest design that delivers the workflow. Extract shared code when
multiple apps have a demonstrated need. For workflows that use Markdown as their source of truth,
the files MUST remain readable and editable by household members.

### IV. Reliable and Reversible Changes

Automated writes MUST be limited to the authorized records and validated before they take effect.
Retries MUST preserve a single logical outcome, and conflicting edits MUST preserve existing work
and surface the conflict. Each automated change to a household record MUST leave enough
information to identify it and support correction or reversal without retaining private message
content for that purpose. User-facing success reports MUST reflect confirmed outcomes.

### V. Verification on Real Workflows

Each feature that changes household records, permissions, or external messages MUST have repeatable
checks for the intended outcome and relevant blocked, failed, and repeated actions. Before enabling
the feature for household use, verify the integration through the household-facing entry point
using a disposable workspace or explicitly approved test records. For the Telegram bot, exercise the configured topic, verify the result in the
intended test record, and check reply routing when a reply is part of the workflow.

## Data and Environment Boundaries

- Verification MUST use synthetic or explicitly approved test data and destinations. Tests MUST
  use disposable identities and storage for writes, access changes, and recovery exercises.
- Agent capabilities MUST be explicitly enabled and limited to the workflow. For Telegram,
  restrict the chats and topics the workflow can use and check the triggering actor for privileged
  actions. For file edits, enforce the permitted paths at the tool boundary.
- Each deployed automation MUST expose enough operational information to diagnose failed actions
  and distinguish pending work from completed work, within the privacy limits above.

## Development and Release

- Specs MUST identify the household outcome, the workflow's permission and data boundaries, and
  observable acceptance scenarios. Plans MUST state how the applicable principles are met.
- Changes to permissions, external destinations, or persistent writes MUST explain their failure
  behavior and how operators can disable the change or recover affected records.

## Governance

This constitution governs feature specs, plans, reviews, and releases across the repository.
Reviews MUST check the applicable principles and cite the verification that supports release.
Resolve conflicts with this constitution before release or amend the governing rule.

Amendments require project owner approval. Record the rationale, affected apps or workflows, any
transition work, and the amendment date. Use a major version for incompatible governance changes,
a minor version for new or materially expanded rules, and a patch version for clarifications that
preserve existing obligations.

**Version**: 1.1.0 | **Ratified**: 2026-12-04 | **Last Amended**: 2026-12-07
