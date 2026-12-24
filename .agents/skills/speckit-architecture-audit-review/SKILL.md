---
name: speckit-architecture-audit-review
description: Run the Cauce architecture-audit admission controller on the raw diff with deterministic guardrails, diff hazard scanning, live revision freshness, and structured Runtime Signal Trace attestation.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.review.md
  version: 2.0.0
---

# Hostile Architecture Diff Audit (`after_implement` / `after_converge` Hook)

You are running the mandatory `after_implement` / `after_converge` architecture & runtime-signal diff audit hook.

## Single Source of Truth

The canonical 9-rule audit rubric, live revision freshness check, and Runtime Signal Trace attestation gate live in `.cauce/architecture-audit/workflow.mjs`. Deterministic static guardrails (`check-ios-guardrails.py`, `--structural-inventory`, `--diff-hazards`) run automatically in `preflight` before any zero-context auditor is spawned.

## Execution (Cauce Admission Controller)

1. If no source files were added or modified (`git diff origin/master...HEAD`, `git diff --cached`, `git diff`, and untracked source files are all empty), emit `Architecture Diff Audit: PASS (no source changes)` and return.
2. Run the Cauce admission controller against the live repo with a fresh, zero-context auditor command (`auditorCmd` receives `CAUCE_AUDIT_BRIEF_FILE`, `CAUCE_TARGET_REVISION`, `CAUCE_REQUIRES_SIGNAL_TRACE`, `CAUCE_DB`, and a scoped `CAUCE_WRITER` token for `review.*` only):
   ```sh
   ~/Work/cauce/cauce.mjs run .cauce/architecture-audit/workflow.mjs \
     '{"mode":"review","repo":".","baseRef":"origin/master","auditorCmd":"<zero-context-auditor-cmd>"}'
   ```
3. Verify the terminal step in `cauce status <db>` is **`passed`** (do **not** rely solely on exit code `0`, because terminal `failed` also exits `0`). Any post-preflight edit on disk or missing `review.signal_trace` on a hazard diff mechanically blocks `passed`.

## Gate Resolution

- **On `step: passed`:** Report the verified verdict and proceed.
- **On `step: failed` (or blocked):**
  1. Do **NOT** rationalize the violation or leave a TODO.
  2. Fix every violation at the owning boundary (deleting legacy paths or special cases rather than patching around them).
  3. If a real platform constraint genuinely forces an exception, **STOP and report the constraint to the user** before shipping.
  4. Re-run tests/guardrails and re-run the Cauce workflow until `cauce status` reaches `step: passed`.
