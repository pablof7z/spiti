# Validation

Use disposable simulators and the synthetic Todo hierarchy fixture. Set `TODO_SIMULATOR_ID` to an installed compact iPhone or regular-width iPad.

```sh
xcodebuildmcp simulator test --scheme Spiti --configuration Debug \
  --simulator-id "$TODO_SIMULATOR_ID" --extra-args=-only-testing:SpitiTests/TodosTests
xcodebuildmcp simulator test --scheme SpitiUIReview --configuration Debug \
  --simulator-id "$TODO_SIMULATOR_ID" \
  --extra-args=-only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testTodoHierarchyDragSwipeAndLinkedPreview
```

The UI review checks that “Thing 1.2” is indented under “Research”, the source document shows the new order after dragging, swipe removal can be undone, and the same prose excerpt appears in Todos and the source note. Run the iPhone in dark appearance with maximum accessibility text and pass `{"testRunnerEnv":{"SPITI_UI_REVIEW_LARGE_TYPE":"1"}}` via `--json` to focus that pass on reading and completion. Inspect the screenshots in the test result.

Use the [simulator review guide](../../apps/ios/DESIGN.md#review-a-running-build) for setting appearance and text size and exporting attachments.
