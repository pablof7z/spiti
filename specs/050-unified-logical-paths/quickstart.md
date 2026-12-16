# Quickstart Validation Guide: Unified Logical Paths & Scoped `--force`

## Prerequisites

- Host Rust toolchain via `tools/bazelw`
- Xcode / Simulator & Mac Catalyst toolchain for iOS verification

## 1. Host Rust Unit & Integration Tests

```bash
tools/bazelw test //...
tools/bazelw build --config=fmt-check //...
python3 apps/backend/tests/search_cli.py
```

Expected: All targets pass, including:
- `notes-peer` unit tests for `LogicalPath` & `PathResolver` (root, `path1.md`, solo `path1/README.md`, coexisting `path1.md` + `path1/README.md`, case-insensitive `readme.md`, literal `.md` names, hints).
- `apps/backend` tests for `spiti` CLI (`list`, `read`, `edit`, `edit --json`, `properties`, `search`, `hooks test`), bare `--force` rejection, `--force-help`, `--force accept-md-extension`, `--force skip-read-check`, and `--force ignore-hook-filter`.

## 2. Live CLI Smoke Check (Disposable Group / Local Daemon)

```bash
# Help for force options
spiti --force-help

# Bare --force must fail
spiti edit /test --title "x" --force   # expect non-zero + --force-help hint

# Accidental .md creation must fail
spiti edit /projects/workout.md --title "Workout"  # expect blocked/error

# Intentional .md creation succeeds with accept-md-extension
spiti edit /projects/workout.md --title "Workout" --force accept-md-extension
spiti read /projects/workout.md --json  # expect path: "/projects/workout.md"
```

## 3. iOS / Mac Catalyst Verification

```bash
apps/ios/scripts/build-notes-peer.sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

Run `SpitiTests` (including `WorkspacePath` / `WorkspaceSidebarTree` / `QuickOpen` tests with coexisting `path1.md` + `path1/README.md` showing both `/path1` and `/path1/README` cleanly).
