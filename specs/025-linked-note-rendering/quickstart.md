# Validate linked note rendering

Build the NotesPeer package as described in the repository release guide. Run the tests on a disposable installed iPhone simulator.

```sh
xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti \
  -destination "id=$NOTES_SIMULATOR_ID" -only-testing:SpitiTests/NoteMarkdownTests \
  -only-testing:SpitiTests/NoteDocumentTests
xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview \
  -destination "id=$NOTES_SIMULATOR_ID" \
  -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testLinkedNoteDescriptionsAndHashtags
```

Repeat the UI test in dark appearance with accessibility text size. Export the result attachments and inspect the descriptions, tag colors, and surrounding rows. The test opens a linked note, returns, and opens hashtag search.
