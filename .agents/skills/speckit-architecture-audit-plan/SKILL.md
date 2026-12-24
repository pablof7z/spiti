---
name: speckit-architecture-audit-plan
description: Run the Cauce architecture-audit admission controller on plan.md and spec.md using the single-source-of-truth 9-rule policy in .cauce/architecture-audit/workflow.mjs.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.plan.md
  version: 2.0.0
---

# Hostile Architecture Plan Audit (`after_plan` Hook)

You are running the mandatory `after_plan` architecture & runtime-signal audit hook.

## Single Source of Truth

The canonical 9-rule audit rubric, live revision pinning, structural inventory preflight, and attestation validator live in `.cauce/architecture-audit/workflow.mjs` (`AUDIT_RULES`, `buildAuditBrief`, `validateAttestation`). Do **not** duplicate rule text here.

## Execution (Cauce Admission Controller)

1. Locate the active feature's `plan.md` and `spec.md` (via `.specify/scripts/bash/check-prerequisites.sh --json` or `specs/<feature>/`).
2. Run the Cauce admission controller against `plan.md` + `spec.md` with a fresh, zero-context auditor command (`auditorCmd` receives `CAUCE_AUDIT_BRIEF_FILE`, `CAUCE_TARGET_REVISION`, `CAUCE_DB`, and a scoped `CAUCE_WRITER` token for `review.*` only):
   ```sh
   ~/Work/cauce/cauce.mjs run .cauce/architecture-audit/workflow.mjs \
     '{"mode":"plan","repo":".","planPath":"<plan.md>","specPath":"<spec.md>","auditorCmd":"<zero-context-auditor-cmd>"}'
   ```
3. Verify the terminal step in `cauce status <db>` is **`passed`** (do **not** rely solely on exit code `0`, because terminal `failed` also exits `0`).

## Gate Resolution

- **On `step: passed`:** Report the verified boundary summary and continue.
- **On `step: failed` (or blocked):**
  1. Do **NOT** rationalize the violation or argue it is the smallest diff.
  2. Reshape `plan.md` (and `tasks.md` if present) to fix the owning boundary and delete obsolete paths in the same wave.
  3. If a genuine platform or protocol constraint forces an exception, **STOP and surface the constraint to the user**.
  4. Re-run the Cauce workflow until `cauce status` reaches `step: passed`.
