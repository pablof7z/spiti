---
name: speckit-architecture-audit-plan
description: Independently audit plan.md and spec.md with a zero-context hostile principal engineer to catch hardcoded exceptions, SRP leaks, legacy shims, wrong ownership, and YAGNI before implementation.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: architecture-audit:commands/speckit.architecture-audit.plan.md
  version: 1.0.0
---

# Hostile Architecture Plan Audit (`after_plan` Hook)

You are running the mandatory `after_plan` architecture & SRP audit hook.

## Scope Check

1. Locate the active feature's `plan.md` and `spec.md` (via `.specify/scripts/bash/check-prerequisites.sh --json` or the active `specs/<feature>/` directory).
2. Run `python3 apps/ios/scripts/check-ios-guardrails.py --structural-inventory` and include its output alongside `plan.md` and `spec.md` so the reviewer sees which touched files are already oversized monoliths.

## Independent Audit (Never Grade Your Own Plan)

Spawn a **fresh, zero-context read-only subagent** (for example `research` or an isolated reviewer subagent). Pass it **only** the paths to `plan.md` and `spec.md` — do **not** pass your own rationale, excuses, or conversation history — with this exact brief:

> You are a hostile principal software engineer reviewing `plan.md` against `spec.md`. Read ONLY those files (and any existing source files they reference to check real boundaries).
>
> Fail the plan if it introduces ANY of these eight architectural defects:
> 1. **Hardcoded exceptions / special-case lists:** Branching on literal names or paths (e.g., `README.md`, `"views"`, `"lock"`, special-case directory prefixes like `asset/{uuid}`, or consumer-side forks for note vs. view vs. virtual path) outside the single boundary layer that owns that mapping.
> 2. **SRP / layer & opaque-boundary leaks:** Exposing internal IDs/UUIDs in user or agent interfaces, callers inspecting, trimming, or synthesizing a boundary's internal string/path format instead of passing opaque boundary values, dumping filesystem/history metadata into user content/frontmatter, routing binary blobs through text/CRDT layers, or spawning duplicate processes instead of IPC.
> 3. **Dual paths / legacy shims:** Keeping an old mechanism alongside a new one, preserving compatibility layers when there are no external callers, or bolting a workaround onto an obsolete model instead of fixing the owning boundary.
> 4. **Wrong owner:** Placing a neighboring system's policy inside this repo/layer (e.g., Mosaico orchestration lifecycle inside Spiti+, UI rules inside storage, storage rules inside UI).
> 5. **YAGNI from examples:** Building viewers, caps, or extra machinery for illustrative examples rather than the stated requirement.
> 6. **Duplicated mechanism / missed shared primitive:** Copying a pattern, fix, or helper from another file/feature instead of extracting a shared primitive underneath both callers (e.g., fixing the same bug in two parallel implementations, or adding a second way to do something an existing primitive already solves).
> 7. **Monolith dumping / mixed-responsibility files:** Growing an already-oversized file (>1,000 non-comment code lines in `--structural-inventory`) or bundling unrelated owners in one file (e.g., mixing keymap persistence, command catalog, router, and menu bar UI) instead of extracting cohesive single-owner files.
> 8. **Hand-synced parallel registries:** Adding or extending a hand-maintained list/table/switch that mirrors another ID enum or catalog (e.g., `CommandID` vs `CommandRegistry.builtIns` vs `listCommandDescriptors()` vs menu buttons) instead of projecting from one single-source-of-truth catalog.
>
> Return:
> - `VERDICT: PASS` with a concise table of `(Concern | Single Owning Boundary | Why No Special Case Is Needed)`, OR
> - `VERDICT: FAIL` listing every violation, which of the 8 rules it breaks, and the clean first-principles boundary/ownership fix required.

## Gate Resolution

- **On `VERDICT: PASS`:** Report the verdict table and continue.
- **On `VERDICT: FAIL`:**
  1. Do **NOT** rationalize the exception or argue it is the smallest diff.
  2. Reshape `plan.md` (and `tasks.md` if present) to fix the owning boundary and delete obsolete paths in the same wave.
  3. If a genuine platform or protocol constraint truly forces an exception, **STOP and surface the constraint to the user** — never silently approve it.
  4. Re-run the independent audit until it returns `VERDICT: PASS`.
