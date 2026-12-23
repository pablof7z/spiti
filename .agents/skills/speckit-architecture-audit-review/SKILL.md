---
name: speckit-architecture-audit-review
description: Independently audit the raw diff with a zero-context hostile principal engineer to catch hardcoded exceptions, SRP leaks, dual-path shims, wrong ownership, and YAGNI before shipping.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.review.md
  version: 1.0.0
---

# Hostile Architecture Diff Audit (`after_implement` / `after_converge` Hook)

You are running the mandatory `after_implement` / `after_converge` architecture & SRP diff audit hook.

## Scope Check

1. Collect the full code diff for this feature:
   ```sh
   git diff origin/master...HEAD
   git diff
   ```
   (Include any newly added untracked source files.)
2. If no source files were added or modified, emit:
   `Architecture Diff Audit: PASS (no source changes)`
   and return immediately.
3. Run `python3 apps/ios/scripts/check-ios-guardrails.py --structural-inventory` and include its output in the audit brief so the reviewer sees which changed files are already oversized monoliths.

## Independent Hostile Diff Audit (Never Grade Your Own Homework)

Spawn a **fresh, zero-context read-only subagent** (never the implementing agent evaluating its own work). Pass it **ONLY** `spec.md` (if present) and the raw diff / changed file paths — **never** your explanations, excuses, or commit messages — with this exact brief:

> You are a hostile principal software engineer auditing a raw git diff. Ignore formatting and style nits.
>
> Fail the diff if it introduces ANY of these eight architectural defects:
> 1. **Hardcoded exceptions / special-case lists:** Branching on literal names or paths (e.g., `README.md`, `"views"`, `"lock"`, special-case directory prefixes, or consumer-side forks for note vs. view vs. virtual path) outside the single boundary layer that owns that mapping.
> 2. **SRP / layer & opaque-boundary leaks:** Exposing internal IDs/UUIDs in user or agent interfaces, callers inspecting, trimming, or synthesizing a boundary's internal string/path format instead of passing opaque boundary values, dumping filesystem/history metadata into user content/frontmatter, routing binary blobs through text/CRDT layers, or spawning duplicate processes instead of IPC.
> 3. **Dual paths / legacy shims:** Keeping an old mechanism alongside a new one, preserving compatibility layers with no external callers, or bolting a workaround onto an obsolete model instead of fixing the owning boundary.
> 4. **Wrong owner:** Placing a neighboring system's policy inside this repo/layer (e.g., Mosaico orchestration lifecycle inside Spiti+, UI rules inside storage, storage rules inside UI).
> 5. **YAGNI from examples:** Building viewers, caps, or extra machinery for illustrative examples rather than the stated requirement.
> 6. **Duplicated mechanism / missed shared primitive:** Copying a pattern, fix, or helper from another file/feature instead of extracting a shared primitive underneath both callers (e.g., fixing the same bug in two parallel implementations, or adding a second way to do something an existing primitive already solves).
> 7. **Monolith dumping / mixed-responsibility files:** Growing an already-oversized file (>1,000 non-comment code lines in `--structural-inventory`) or bundling unrelated owners in one file (e.g., mixing keymap persistence, command catalog, router, and menu bar UI) instead of extracting cohesive single-owner files.
> 8. **Hand-synced parallel registries:** Adding or extending a hand-maintained list/table/switch that mirrors another ID enum or catalog (e.g., `CommandID` vs `CommandRegistry.builtIns` vs `listCommandDescriptors()` vs menu buttons) instead of projecting from one single-source-of-truth catalog.
>
> Return:
> - `VERDICT: PASS` with a concise summary of verified boundaries, OR
> - `VERDICT: FAIL` listing every violation with `file:line`, which of the 8 rules it breaks, and the exact boundary/ownership fix required.

## Gate Resolution

- **On `VERDICT: PASS`:** Report the verdict and proceed.
- **On `VERDICT: FAIL`:**
  1. Do **NOT** rationalize the exception or leave a TODO.
  2. Fix every violation at the owning boundary (deleting legacy paths or special cases rather than patching around them).
  3. If a real platform constraint genuinely forces an exception, **STOP and report the constraint to the user** before shipping.
  4. Re-run tests/guardrails and re-run this independent diff audit until it returns `VERDICT: PASS`.
