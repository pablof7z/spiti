---
name: deploy
description: Builds, verifies, commits, and ships the current Spiti+ revision to the requested delivery targets. Use when Pablo says `$deploy`, asks to deploy, rebuild, relaunch, send to TestFlight, install on his iPhone or Mac, or update Kind2.
argument-hint: "[all|testflight|iphone|mac|kind2]"
---

# Deploy Spiti+

## Quick start

`$deploy` means ship the current committed work to all available targets: TestFlight, Pablo’s iPhone, this Mac, and Kind2. `$deploy testflight iphone` limits the release to named targets.

## Why

A deployment is complete only when the requested artifact is installed or accepted by its destination, not merely built. Preserve unrelated work and report every target separately.

## Workflow

1. Work from `/Users/pablofernandez/Work/household`. Read `AGENTS.md`, inspect `git status --short`, current branch, latest commit, and the requested targets. Never stage, overwrite, or reset unrelated changes.
2. Default to `all`. Treat `testflight`, `iphone`, `mac`, and `kind2` as independently successful targets. If a physical device or Kind2 is unavailable, continue the other requested targets and report that target as blocked.
3. Run relevant checks before shipping. For iOS changes, rebuild the peer package with `apps/ios/scripts/build-notes-peer.sh`; use the project’s available tests. Regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen generate --spec apps/ios/project.yml` after changing `project.yml`.
4. Commit the finished source changes before deployment. When pushing from a shared checkout that may contain unrelated unstaged edits, run `git fetch origin master` and push directly when fast-forwardable rather than running `git pull --rebase` (use a separate worktree or `--autostash` only when behind). A TestFlight release also increments `CURRENT_PROJECT_VERSION` in `apps/ios/project.yml`, regenerates the project, and commits the build-number bump. Never reuse a build number Apple has accepted.
5. **TestFlight:** *(explicit exclusion from `tools/xcode-verify`)* archive `Spiti` for `generic/platform=iOS` with automatic provisioning into a temporary `.xcarchive` outside `~/Library/Caches/spiti-xcode-verify` (remove the temp archive/export dir after upload confirmation). Export with `method=app-store`, `destination=upload`, and team `456SHKPP26`. Set `PATH=/usr/bin:/bin:/usr/sbin:/sbin` for the export: Xcode’s `/usr/bin/rsync` otherwise starts Homebrew rsync and fails with `--extended-attributes: unknown option`. Confirm `EXPORT SUCCEEDED`, the archive records `uploadedBuildNumber`, and say that Apple processing still precedes TestFlight availability. If App Store Connect reports **Missing Compliance** or asks which encryption algorithms the app uses, always select **None** and continue without stopping or asking; every build is for internal distribution to the internal test group.
6. **Pablo’s iPhone:** discover the currently available physical device with `xcrun devicectl list devices`; choose `Pablo’s iPhone`, not a simulator. Build signed Debug via `tools/xcode-verify --export-product "Debug-iphoneos/Spiti.app=$STAGE/Spiti.app" build -project apps/ios/Spiti.xcodeproj -scheme Spiti -configuration Debug -destination "id=$UDID" -allowProvisioningUpdates` (reuses the single warm queue, preserves signing, and avoids duplicate DerivedData), install `$STAGE/Spiti.app` via `xcrun devicectl device install app`, launch `app.pfer.spiti` with `xcrun devicectl device process launch`, and remove `$STAGE` on exit.
7. **This Mac:** build signed Release Mac Catalyst for arm64 via `tools/xcode-verify --export-product "Release-maccatalyst/Spiti.app=$STAGE/Spiti.app" build -project apps/ios/Spiti.xcodeproj -scheme Spiti -configuration Release -destination "platform=macOS,arch=arm64,variant=Mac Catalyst" -allowProvisioningUpdates` (reuses the single warm queue, preserves signing, and avoids duplicate DerivedData).
   - Author a changelog note in Pablo's Personal Spiti at `projects/spiti/changelog/YYYY-MM-DD-<slug>` via `spiti apply -g personal` (plain-language user-facing summary of what changed and what to test, with `author` set to your current agent handle, e.g. `tide-204-agy`). Today's and yesterday's notes stay directly under `projects/spiti/changelog/` so they appear on the tree; `deploy-mac-restart.sh` automatically archives older entries into `projects/spiti/changelog/YYYY-MM/DD-<slug>`.
   - Never `pkill` or `killall` a running `app.pfer.spiti` directly; run `apps/ios/scripts/deploy-mac-restart.sh --app "$STAGE/Spiti.app" --changelog "projects/spiti/changelog/YYYY-MM-DD-<slug>"` and remove `$STAGE` on exit.
   - If `Spiti+.app` is **not running**, the script atomically swaps `~/Applications/Spiti+.app`, records the changelog path in `applied.json`, opens Spiti+, and prints `"status": "installed-and-launched"`. Verify the process launches.
   - If `Spiti+.app` **is running**, the script verifies `codesign`, stages `~/Applications/.Spiti+.app.staged`, appends the changelog path to `pending.json`, ensures `app.pfer.spiti.relauncher` is active, notifies `SpitiMacRelauncherPlugin` for the 60s graceful restart countdown, and prints `"status": "staged-pending-restart"`. On relaunch, the plugin opens the changelog note directly (1–2 deploys) or `/projects/spiti/changelog/since-last-launch` (>2 deploys). Treat `staged-pending-restart` as a verified Mac delivery (do not kill the user's running app).
8. **Kind2:** first inspect the live remote contract through the `kind2` SSH alias: service unit, release directory, user, executable, and health endpoint. Use that discovered contract, deploy an atomic release, restart only the affected service, and verify it is active and reachable. Do not guess a remote path, use `sudo` interactively, or create server state when the host has not been provisioned. Mark it blocked with the missing setup instead.
9. Inspect final Git status, versions, install/launch results, and remote health. Report the version/build, commit, each target’s result, and actionable blockers.

## Anti-patterns

**WRONG:** claim deployment after `xcodebuild build` or assume every SSH host uses the checked-in example service paths.

**RIGHT:** verify the final destination: Apple upload receipt, installed and launched app, or live server health.

## Checklist

- Unrelated working-tree changes preserved.
- Source and release-bump commits created when applicable.
- Every requested target independently verified or explicitly blocked.
- TestFlight export uses the system-only PATH workaround.
- Final report distinguishes uploaded, processing, installed, staged-pending-restart, launched, active, and blocked.

## Reference

Target configuration is in `apps/ios/project.yml`; the iOS native dependency builder is `apps/ios/scripts/build-notes-peer.sh`; Kind2’s intended service and Caddy templates are in `apps/backend/deploy/`.
