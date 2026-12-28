# Quickstart Validation Guide (`066-omnibar-uniform-primitives`)

Runnable end-to-end validation steps to prove the refactor works across Swift, Rust, and Android.

## 1. Static Guardrails (iOS & Android)

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
python3 apps/android/scripts/check-android-guardrails.py
```

**Expected:** Both exit `0` with zero violations (verifies `pbxproj` sync, ≤1,000 non-comment LOC ceiling on new Swift files, zero new `@Published` on `WorkspaceStore.swift`, zero `TimelineView(.animation)`, zero hardcoded plugin IDs in core, and zero legacy terminology).

## 2. Host Rust Build, Formatting & Tests

```sh
WORKLOAD_QUEUE_TITLE="066 omnibar uniform primitives" WORKLOAD_QUEUE_REASON="Rust unit tests and fmt check" \
  tools/bazelw test //... && tools/bazelw build --config=fmt-check //...
```

**Expected:** All Rust tests pass, including `crates/notes-peer/src/workspace_url.rs` (`?disposition=<kebab>&split-size=<wireValue>`) and `apps/backend` `spiti open --split=right --split-size=33%` `"run"` RPC & `--print-url` tests.

## 3. Apple Unit & UI Review Suites (`SpitiTests` + `SpitiUIReviewTests`)

```sh
WORKLOAD_QUEUE_TITLE="066 omnibar uniform primitives" WORKLOAD_QUEUE_REASON="SpitiTests and UI review" \
  tools/xcode-verify test \
    -project apps/ios/Spiti.xcodeproj \
    -scheme Spiti \
    -destination 'platform=macOS,variant=Mac Catalyst' \
    -only-testing:SpitiTests/LauncherTests \
    -only-testing:SpitiTests/KeymapStoreTests \
    -only-testing:SpitiTests/CommandPipelineTests \
    -only-testing:SpitiTests/WorkspaceURICommandTests
```

**Expected:** Every `-only-testing` selection has passing tests proving:
- Optional `.disposition` does not hijack `↩` into composition mode (`plugin.terminal.new`, `navigation.home`, `workspace.switch-group`).
- `StepParameterEditor` dynamically reveals `split-size` (`Width`/`Height`) for splits and prunes `split-size` on disposition change without clobbering Layer-2 plugin args.
- `@TaskLocal` placement threads `PanePlacement` (including `split-size`) into `TerminalUIPlugin` without `@MainActor` reentrancy leaks.
- `⌘T` sets `defaultParameterOverrides = [.disposition: .string("new-tab")]`, renders `"New Tab"` via `ParameterTypeRegistry.displayTitle`, and applies only to commands whose `.disposition` parameter allows it.
- `workspace.open-uri` opens non-existent local paths as drafts (`prepareNewNoteDraft`) and rekeys/prunes pinned paths via `pathParameterIDs` covering `.uri`.
- `SpitiNoteDeepLink` and `SpitiFolderDeepLink` parse/emit canonical `?disposition=&split-size=` with `"local"` sentinel and zero `spiti://note?`.

## 4. Android JVM Verification (on M1)

Run the Android `core-domain` and `app` JVM unit tests on M1 per `~/.agents/skills/m1-simulator-tests/SKILL.md`, covering `PathPinnedCommandsTest`, `NotesInviteLinkParserTest`, `ViewDocumentTest`, and `WorkspaceLauncherCommandsTest`.
