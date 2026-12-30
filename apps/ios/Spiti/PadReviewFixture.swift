#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
import Foundation
import NotesPeer
import SpitiPluginKit
import SpitiPadPlugin

@MainActor
enum PadReviewFixture {
    static func seed(in store: WorkspaceStore) async {
        let padID = PadUIPlugin.id
        let homeMarkdown = """
        # Home

        - [Test 1](tests/pad-tests/test-1.md)
        - [Review the plan](tests/pad-tests/review.md)
        """
        let testMarkdown = """
        ---
        mosaico: "true"
        ---
        # Test 1

        Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.

        Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.

        Sed ut perspiciatis unde omnis iste natus error sit voluptatem accusantium doloremque laudantium, totam rem aperiam, eaque ipsa quae ab illo inventore veritatis et quasi architecto beatae vitae dicta sunt explicabo.

        Filler paragraph four for scroll testing in Pad annotations on compact iPhone screens.

        Filler paragraph five for scroll testing in Pad annotations on compact iPhone screens.

        Filler paragraph six for scroll testing in Pad annotations on compact iPhone screens.

        Filler paragraph seven for scroll testing in Pad annotations on compact iPhone screens.

        Filler paragraph eight for scroll testing in Pad annotations on compact iPhone screens.

        Filler paragraph nine for scroll testing in Pad annotations on compact iPhone screens.

        Below the fold highlighted target passage for scrolled tap testing.
        """
        store.edit("home.md", text: homeMarkdown)
        try? store.notes.saveNote(path: "tests/pad-tests/test-1.md", markdown: testMarkdown)
        try? store.reload()
        struct PadCreateSeedPayload: Encodable, Sendable {
            let body: String?
            let utf16_start: Int
            let utf16_end: Int
        }
        let ns = testMarkdown as NSString
        let padSeeds: [(String, String?, String, String)] = [
            ("Lorem ipsum dolor sit amet", "Inline comment demo. This thread is anchored to paragraph one.", "Codex", "agent"),
            ("voluptate velit esse cillum dolore", nil, "Codex", "agent"),
            ("Sed ut perspiciatis", "This is a comment on paragraph three.", "Pablo", "human"),
            ("Below the fold highlighted target", "Scrolled comment below the fold.", "Pablo", "human"),
        ]
        for (needle, body, author, role) in padSeeds {
            let range = ns.range(of: needle)
            guard range.location != NSNotFound else { continue }
            let payload = PadCreateSeedPayload(body: body, utf16_start: range.location, utf16_end: NSMaxRange(range))
            try? await store.pluginHost.noteData.invokeNoteAction(
                for: "/tests/pad-tests/test-1", pluginID: padID, actionID: "create",
                payload: payload, author: author, role: role, invocationContext: nil
            )
        }
        store.pluginHost.notifyScopedNoteDataMutation(logicalPath: "/tests/pad-tests/test-1", pluginID: padID)

        let reviewPath = "/tests/pad-tests/review"
        let reviewMarkdown = "# Review the plan\n\nThe delivery window is Tuesday morning.\n\nThe notice goes to everyone on the team."
        try? store.notes.saveNote(path: "tests/pad-tests/review.md", markdown: reviewMarkdown)
        try? store.reload()
        let reviewText = reviewMarkdown as NSString
        let passage = reviewText.range(of: "Tuesday morning")
        let question: CommandValue = .object([
            "body": .string("When should we deliver?"),
            "question": .object(["options": .array([
                .object(["wording": .string("Keep Tuesday")]),
                .object(["wording": .string("Move to Wednesday")]),
            ])]),
            "utf16_start": .int(Int64(passage.location)),
            "utf16_end": .int(Int64(NSMaxRange(passage))),
        ])
        try? await store.pluginHost.noteData.invokeNoteAction(
            for: reviewPath, pluginID: padID, actionID: "create",
            payload: question, author: "Reviewer", role: "agent"
        )
        let commentPassage = reviewText.range(of: "everyone on the team")
        try? await store.pluginHost.noteData.invokeNoteAction(
            for: reviewPath, pluginID: padID, actionID: "create",
            payload: PadCreateSeedPayload(
                body: "Please include the handoff details.",
                utf16_start: commentPassage.location, utf16_end: NSMaxRange(commentPassage)
            ),
            author: "Reviewer", role: "human"
        )
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_FAIL_FIRST_SEND"] == "1",
           let bridge = store.pluginHost.noteData as? SpitiPluginNoteDataBridge {
            bridge.beforeAction = { [weak bridge] path, pluginID, actionID in
                guard path == reviewPath, pluginID == padID, actionID == "commit-review" else { return }
                bridge?.beforeAction = nil
                throw PluginNoteActionRejection(detail: "The workspace couldn’t save replies. Try again.")
            }
        }
    }
}
#endif
