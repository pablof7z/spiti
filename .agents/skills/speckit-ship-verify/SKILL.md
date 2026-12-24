---
name: speckit-ship-verify
description: Mandatory after_implement hook that interrogates significant diffs, merges verified work to master, and deploys to Mac, iPhone, and Kind2 (excluding TestFlight unless explicitly requested) without pausing to ask permission.
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: spiti
  source: ship-verify:commands/speckit.ship-verify.md
  version: 1.0.0
---

# Ship & Verify (`after_implement` Hook)

You are running the mandatory `after_implement` ship-and-verify hook.

## Non-Negotiable Rule

Never stop at the end of implementation to ask "when you say the word", "want me to merge?", or "should I deploy?". Finish the full delivery loop automatically.

## Workflow

1. **Post-implementation interrogate (for significant changes).**
   - If the diff touches CRDT/storage, daemon/CLI protocol, sync/auth, or multi-file UI/behavioral flows, run an adversarial `interrogate` review against the actual diff (`git diff origin/master...HEAD`).
   - Fix every verified technical bug or regression automatically, add regression tests, and re-run the affected test suites.
   - Apply the [Android verification rule in AGENTS.md](../../../AGENTS.md#spiti-for-android) when deciding whether Android checks gate delivery.
2. **Land on `master` (and leave the main checkout on `master`).**
   - Fetch `origin/master`, merge or rebase the verified work cleanly onto `master` (resolving any conflicts and re-running `check-ios-guardrails.py` + affected tests), and push `origin/master`.
   - **Never leave the main checkout (`/Users/pablofernandez/Work/household`) on a non-`master` branch.** If another clean worktree holds `master` and blocks `git checkout master`, detach that other worktree first (`git -C <worktree> checkout --detach`), then switch the main checkout to `master`, fast-forward it to `origin/master`, and delete the merged feature branch (`git branch -d <branch>`).
   - Verify `git branch --show-current` is `master` and `HEAD == origin/master` before finishing.
3. **Deploy everywhere except TestFlight.**
   - Follow `.agents/skills/deploy/SKILL.md` for `mac`, `iphone`, and `kind2`.
   - **Skip `testflight`** (and skip the `CURRENT_PROJECT_VERSION` build-number bump) unless the user explicitly requested TestFlight in this task.
   - Verify each target independently (installed + launched or `staged-pending-restart` via `apps/ios/scripts/deploy-mac-restart.sh` on Mac; installed + launched on Pablo's iPhone; active systemd service + live sync on Kind2).
4. **Report.**
   - State the landed `master` commit, any post-impl interrogate findings fixed, and each target's verified deployment status.
