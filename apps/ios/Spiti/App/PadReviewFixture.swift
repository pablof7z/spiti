import SpitiDesignSystem
#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
import Foundation
import NotesPeer
import SpitiExtensionPoints
import SpitiPadPlugin
import UIKit
import SpitiCore

@MainActor
enum PadReviewFixture {
    static func seed(in store: WorkspaceStore) async {
        let padID = PadModule.moduleID
        let keyboardReview = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_PAD_KEYBOARD"] == "1"
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_PAD_MARKED_WORDING"] == "1" {
            installMarkedWordingFixture()
        }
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
        let followUpLink = "\n- [Review the handoff](tests/pad-tests/handoff.md)"
        store.edit("home.md", text: homeMarkdown + (keyboardReview ? followUpLink : ""))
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
        let padStore = PadStoreBridge(
            store: store.notes.padStore(),
            documentRevisionProvider: { [weak store] path in
                store?.pluginHost.documentRevision(for: path) ?? 0
            }
        )
        for (needle, body, author, role) in padSeeds {
            let range = ns.range(of: needle)
            guard range.location != NSNotFound else { continue }
            _ = try? await padStore.createThread(
                logicalPath: "/tests/pad-tests/test-1",
                utf16Start: UInt32(range.location),
                utf16End: UInt32(NSMaxRange(range)),
                body: body,
                author: author,
                role: role
            )
        }
        store.pluginHost.notifyScopedNoteDataMutation(logicalPath: "/tests/pad-tests/test-1", pluginID: padID)

        let reviewStoragePath = "tests/pad-tests/review.md"
        let reviewPath = store.pathCatalog.logicalPath(forStorage: reviewStoragePath)
        let reviewIntro = keyboardReview ? """

        The team has agreed on the delivery checklist. Please review the remaining decision before sharing the plan.

        The handoff includes a short briefing and a written summary. The coordinator will send both after we settle on the delivery window.

        The support team will be available throughout the handoff. They have asked for the final schedule to include time to verify the checklist and answer questions.

        """ : ""
        let reviewMarkdown = "# Review the plan\n" + reviewIntro
            + "\nThe delivery window is Tuesday morning.\n\nThe notice goes to everyone on the team."
        let tallQuestion = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_PAD_TALL_QUESTION"] == "1"
        let prompt = "When should we deliver?" + (tallQuestion ? String(repeating:
            "\nPlease confirm the handoff schedule with the teams that will need to be on call.", count: 10
        ) : "")
        await seedQuestion(in: store, storagePath: reviewStoragePath, markdown: reviewMarkdown, passage: "Tuesday morning",
                           prompt: prompt, options: ["Keep Tuesday", "Move to Wednesday"])
        if keyboardReview {
            await seedQuestion(
                in: store, storagePath: "tests/pad-tests/handoff.md",
                markdown: "# Review the handoff\n\nThe handoff is currently in the team room.",
                passage: "team room", prompt: "Where should we meet?", options: ["Keep the team room", "Move outside"]
            )
        }
        let reviewText = reviewMarkdown as NSString
        let commentPassage = reviewText.range(of: "everyone on the team")
        _ = try? await padStore.createThread(
            logicalPath: reviewPath,
            utf16Start: UInt32(commentPassage.location),
            utf16End: UInt32(NSMaxRange(commentPassage)),
            body: "Please include the handoff details.",
            author: "Reviewer",
            role: "human"
        )
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_FAIL_FIRST_SEND"] == "1" {
            PadStoreBridge.failNextCommitReview = { path in
                guard path == reviewPath else { return nil }
                PadStoreBridge.failNextCommitReview = nil
                return "The workspace couldn’t save replies. Try again."
            }
        }
    }

    private static func installMarkedWordingFixture() {
        // Use the native input pipeline without relying on the simulator's installed input methods.
        NotificationCenter.default.addObserver(
            forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main
        ) { notification in
            MainActor.assumeIsolated {
                guard let editor = notification.object as? UITextView,
                      editor.accessibilityLabel == "Option wording" else { return }
                editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
                let markedText = " 午前"
                editor.setMarkedText(markedText, selectedRange: NSRange(location: markedText.utf16.count, length: 0))
            }
        }
    }

    private static func seedQuestion(
        in store: WorkspaceStore, storagePath: String, markdown: String, passage: String, prompt: String, options: [String]
    ) async {
        try? store.notes.saveNote(path: storagePath, markdown: markdown)
        try? store.reload()
        let range = (markdown as NSString).range(of: passage)
        let logicalPath = store.pathCatalog.logicalPath(forStorage: storagePath)
        await PadStoreBridge.seedQuestion(
            in: store.notes,
            logicalPath: logicalPath,
            prompt: prompt,
            options: options,
            utf16Start: range.location,
            utf16End: NSMaxRange(range),
            author: "Reviewer",
            role: "agent"
        )
    }
}
#endif
