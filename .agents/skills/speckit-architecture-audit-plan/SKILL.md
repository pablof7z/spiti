---
name: speckit-architecture-audit-plan
description: Run the Cauce architecture-audit workflow on plan.md and spec.md using the single-source-of-truth 9-rule policy in .cauce/architecture-audit/workflow.mjs.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.plan.md
  version: 3.0.0
---

# Architecture Plan Audit (`after_plan` Hook)

You are running the mandatory `after_plan` architecture & runtime-signal audit hook.

## Single Source of Truth

The canonical 9-rule audit rubric, causal-delta scope boundary, plan-mode abstraction bar, `review.follow_ups` schema, structural inventory preflight, round cap (`DEFAULT_MAX_ROUNDS = 10`), and attestation validator live in `.cauce/architecture-audit/workflow.mjs`. Do **not** duplicate rule text here.

## Execution

1. Locate the active feature's `plan.md` and `spec.md` (via `.specify/scripts/bash/check-prerequisites.sh --json` or `specs/<feature>/`).
2. Run the Cauce workflow with a deterministic `--key` anchored to the feature slug (e.g. `--key plan:068-anchored-inline-plugin-blocks`) so all plan-revision rounds stay under ONE run:
   ```sh
   ~/Work/cauce/cauce.mjs run .cauce/architecture-audit/workflow.mjs \
     --key "plan:<feature-slug>" \
     '{"mode":"plan","repo":".","planPath":"<plan.md>","specPath":"<spec.md>","auditorCmd":"<zero-context-auditor-cmd>"}'
   ```
3. Check the resulting `step` in the JSON output:
   - **`passed`**: Plan audit passed! If `review.follow_ups` is non-empty, run `node tools/record-audit-followups.mjs plan:<feature-slug>`, report the verdict, and continue.
   - **`needs_fixes`**: Reshape `plan.md` (and `tasks.md` if present) to fix every in-scope blocker in `attributes.review.blockers` at the owning boundary, then run the **exact same `cauce run` command with the same `--key`**. Cauce automatically increments `round` and feeds prior blockers to the next auditor.
   - **`escalated`**: The round cap (10 rounds) was reached without passing. **STOP looping immediately and escalate to the user** with the remaining blockers and what changed across rounds.
