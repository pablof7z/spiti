# Validation Quickstart — Inline Notes Views

Run these checks after implementation from a checkout of the exact feature revision. Use disposable synthetic workspaces.

## Build and focused checks

```sh
tools/bazelw build //...
tools/bazelw test //...
tools/bazelw build --config=fmt-check //...
python3 apps/ios/scripts/check-ios-guardrails.py
apps/backend/scripts/build-search-engine.sh
swift test --package-path build/spiti-search -c release --jobs 4
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/InlineViewBlockTests
```

Repeat the focused Apple tests with `-destination "platform=iOS Simulator,id=$NOTES_SIMULATOR_ID"`. Confirm named tests executed. The search-engine tests exercise absolute query regressions and prepared path cases. Regenerate Apple notes-peer bindings via the existing `apps/ios/scripts/build-notes-peer.sh` build path. For a notes-peer change, push the revision, fetch it on M1, and rebuild Android native bindings with `apps/android/scripts/build-notes-peer.sh` on M1 per AGENTS.md. Keep Android build and test execution on M1. Check Apple runtime surfaces using the [native verification table](plan.md#native-ui-verification) and [Spiti+ design guide](../../apps/ios/DESIGN.md#review-a-running-build).

## Synthetic scenarios

1. **Insert and Undo.** Place the caret between two paragraphs and use **Insert Inline View…** in note overflow. Configure the [example filter and display fields](contracts/inline-view-contract.md), verify preview count, and insert. Check the note text and Undo. Repeat from the Command Palette, including an unsaved note and two same-note panes on Catalyst. Cancel and invalidate an originating editor while the form is open. Verify no mutation in either case.
2. **Relative paths.** Create the host `/projects/spiti/overview`, Notes at `/projects/spiti/work` and `/projects/spiti/work/next`, plus `/projects/spiti/workshop` and equivalent fixtures under `/projects/other`. Confirm exact/subtree behavior, existing bounded and negated filters, and exclusion of the lookalike. Open Full View, move the host into `/projects/other`, and verify matching scope, ordering and count in both surfaces. Confirm the authored operand stays relative. Exercise canonical alias changes with the same raw host, a missing host base, and traversal above root. The latter two produce recovery and never show a broadened result.
3. **Metadata and freshness.** Start with Status, Updated and Unread selected. Check trailing vertical order, the leading indicator, missing-value handling, and a distinct archive signal. Open a previously unread result and verify the host’s badge clears. Edit a selected property in another pane or over synthetic sync, then change a filter/sort property and verify the corresponding membership/order refreshes. Deselect every field, save, reopen, and check the empty selection persists. Switch to Cards and back. Verify custom `property:unread` can display independently of the indicator.
4. **Footer and ordinary navigation.** Open an authored note with unlinked children, including an archived-only variant. Confirm no **Unlinked Pages** label or automatic row appears with or without a View. Navigate to the child in the sidebar. Add a matching explicit View and verify it shows that child. Keep unrelated Search preview and title menu checks.
5. **Compatibility and recovery.** Verify archive filtering, limits, expand/collapse, independent blocks, existing reference-bearing and inline Todo workflows, and Kanban column insertion. Check zero results, malformed Markdown, unsupported presentations, read-only host behavior, and untouched Markdown round trips. Simulate a local save failure and retry in the existing editor.
6. **Native review.** Run the same authoring and navigation flow on compact iPhone and Catalyst, and view the form on iPad. Record revision, device, OS, appearance and text size. Capture and inspect light and dark screenshots plus an accessibility text size. Exercise VoiceOver reading order and actions, hardware keyboard operation, wrapping, and normal link navigation.
