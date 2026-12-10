# Problem Definition: Shared Household Research & Document Assistant

- **Slug**: shared-household-agent
- **Created**: 2026-12-08
- **Inputs used**: `intake.md`, `research.md`

## Problem Statement

Household members currently have to do external research, cross-check existing household notes, and manually edit or organize shared documents across separate tools whenever a household question, project, or plan requires more than adding a single line to a task list. Because the existing Telegram capture bot cannot see the shared Spiti+ workspace, cannot perform research, and cannot update general household documents, members either duplicate work manually across apps or leave household records stale and fragmented.

## Affected Users & Stakeholders

- **Users**: **Household members (Pablo, Marina, and any invited adult member)** — need to hand off household research (e.g., projects, logistics, purchases, contacts) and document maintenance from whichever surface they are already using (chat or the household notes app) and see trustworthy, up-to-date results in the shared workspace. `[NEEDS CLARIFICATION: Direct input from Marina on desired workflows, preferred channels, and comfort with automated edits.]`
- **Stakeholders**: **Household operator / project owner (Pablo)** — owns the `kind2` infrastructure, model/API costs, privacy/disclosure approvals under the Household Constitution, and Spiti+ product direction.

## Goals

- Allow any authorized household member to delegate open-ended research and multi-document updates using the household's real, current workspace context rather than copy-pasting between separate AI tools and Spiti+.
- Make delegation equally natural whether a member is chatting in Telegram or working directly inside the Spiti+ app.
- Keep household documents accurate, human-readable, clearly attributed, and easy to inspect or reverse when an automated edit misses the mark.
- Keep household members in control of privacy boundaries, sensitive or locked records, and when the assistant acts or stays quiet.

## Non-Goals

- Autonomous background monitoring of ordinary family conversation or unsolicited interruptions in group chat.
- Replacing human decision-making or taking irreversible external real-world actions (such as sending emails/messages to third parties, booking purchases, or altering household membership/access).
- Supporting arbitrary multi-tenant or public users outside the private household group.
- Replacing manual note editing in Spiti+ or introducing proprietary non-Markdown document formats.

## Success Metrics

- **Delegated task completion rate**: Percentage of household research or document-update requests completed accurately in the shared workspace without manual rework or reformatting (baseline: unknown — no household assistant with workspace access exists today).
- **Multi-member adoption**: Both Pablo and at least one other household member actively delegate and rely on assistant outputs/edits in a typical week (baseline: 0 — current bot is single-file task capture only).
- **Reversibility & safety**: Zero unauthorized edits to locked notes, membership files, or out-of-scope records, and 100% of automated document edits identifiable and reversible by a household member (baseline: unknown for general workspace edits; enforced on single `tasks.md` today).
- **Qualitative trust signal** *(qualitative)*: Household members report that delegating research and doc updates saves effort rather than creating cleanup work or noise (baseline: unknown).

## Cost of Inaction

Household members continue juggling standalone AI chats for research, manual copy-paste into Spiti+ Markdown notes, and a disconnected single-file Telegram task bot whose `tasks.md` never appears in Spiti+. Household projects, contacts, and plans remain harder to keep current across both adults, especially for members who prefer delegating from chat rather than manually structuring Markdown files.

## Open Questions

- [NEEDS CLARIFICATION: Which external cloud model provider(s) and web-search services are authorized to receive household workspace data, and are any folders or records excluded from agent access?]
- [NEEDS CLARIFICATION: Should the assistant edit unlocked household documents directly (relying on diff history and undo) or require explicit member confirmation before writing or deleting?]
- [NEEDS CLARIFICATION: Should Telegram and the Spiti+ app share one continuous household conversation, separate task threads, or per-member private conversations?]
- [NEEDS CLARIFICATION: Should this replace/unify the existing `@transparent_agent_bot` task-capture workflow (and retire isolated `tasks.md`) or coexist alongside it?]
- [NEEDS CLARIFICATION: What does Marina want from a shared household assistant across Telegram and Spiti+?]
