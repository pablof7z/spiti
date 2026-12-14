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
2. **Land on `master`.**
   - Fetch `origin/master`, merge the verified work cleanly onto `master` (resolving any conflicts and re-running `check-ios-guardrails.py` + affected tests), and push `origin/master`.
3. **Deploy everywhere except TestFlight.**
   - Follow `.agents/skills/deploy/SKILL.md` for `mac`, `iphone`, and `kind2`.
   - **Skip `testflight`** (and skip the `CURRENT_PROJECT_VERSION` build-number bump) unless the user explicitly requested TestFlight in this task.
   - Verify each target independently (installed + launched on Mac and Pablo's iPhone; active systemd service + live sync on Kind2).
4. **Report.**
   - State the landed `master` commit, any post-impl interrogate findings fixed, and each target's verified deployment status.
