---
name: speckit-architecture-audit-review
description: Run the Cauce architecture-audit workflow on the raw diff with deterministic guardrails, diff hazard scanning, and Runtime Signal Trace attestation.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.review.md
  version: 3.0.0
---

# Architecture Diff Audit (`after_implement` / `after_converge` Hook)

You are running the mandatory `after_implement` / `after_converge` architecture & runtime-signal diff audit hook.

## Single Source of Truth

The canonical 9-rule audit rubric, causal-delta scope boundary, `review.follow_ups` schema, round cap (`DEFAULT_MAX_ROUNDS = 10`), and Runtime Signal Trace attestation live in `.cauce/architecture-audit/workflow.mjs`. Deterministic static guardrails (`check-ios-guardrails.py`, `--structural-inventory`, `--diff-hazards`) run automatically in `preflight` before any zero-context auditor is spawned.

## Execution

1. If no source files were added or modified (`git diff origin/master...HEAD`, `git diff --cached`, `git diff`, and untracked source files are all empty), emit `Architecture Diff Audit: PASS (no source changes)` and return.
2. Run the Cauce workflow with a deterministic `--key` anchored to the feature/branch (e.g. `--key review:068-anchored-inline-plugin-blocks`) so all fix-and-re-audit rounds stay under ONE run:
   ```sh
   ~/Work/cauce/cauce.mjs run .cauce/architecture-audit/workflow.mjs \
     --key "review:<feature-or-branch-slug>" \
     '{"mode":"review","repo":".","baseRef":"origin/master","auditorCmd":"<zero-context-auditor-cmd>"}'
   ```
3. Check the resulting `step` in the JSON output:
   - **`passed`**: Audit passed! If `review.follow_ups` is non-empty, run `node tools/record-audit-followups.mjs review:<feature-or-branch-slug>`, report the verdict, and proceed.
   - **`needs_fixes`**: Fix every in-scope blocker in `attributes.review.blockers` at the owning boundary (never rationalize or leave a TODO), re-run tests, and run the **exact same `cauce run` command with the same `--key`**. Cauce automatically increments `round` and feeds prior blockers to the next auditor.
   - **`escalated`**: The round cap (10 rounds) was reached without passing. **STOP looping immediately and escalate to the user** with the remaining blockers and what changed across rounds.
