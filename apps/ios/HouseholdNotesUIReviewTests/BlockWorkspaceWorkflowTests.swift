import UIKit
import XCTest

final class BlockWorkspaceWorkflowTests: XCTestCase {
    @MainActor
    func testNotesFolderSettingsAndPickerCancellation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let choose = app.buttons["Choose folder…"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App storage")
        capture("Notes folder in Settings", in: app)
        choose.tap()
        XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 10))
        let cancel = app.buttons["Cancel"].firstMatch
        if !cancel.exists {
            // Files can reopen inside the last browsed directory on compact screens.
            app.tabBars.buttons["Recents"].tap()
        }
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        capture("System folder picker", in: app)
        cancel.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, "App storage")
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOpenExistingFolderAndReopenAfterEditing() throws {
        continueAfterFailure = false
        guard let folderName = ProcessInfo.processInfo.environment["NOTES_FOLDER_REVIEW_FIXTURE"] else {
            throw XCTSkip("No Markdown folder fixture in local Files storage")
        }
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        app.buttons["Choose folder…"].tap()
        let browse = app.tabBars.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        if !browse.isSelected { browse.tap() }
        let openedFolder = app.buttons["\(folderName), Actions Menu"].firstMatch
        if !openedFolder.waitForExistence(timeout: 3) {
            let onDevice = app.staticTexts["On My iPhone"].firstMatch
            if onDevice.waitForExistence(timeout: 3) { onDevice.tap() }
            let folder = app.cells["\(folderName), Folder"].firstMatch
            XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
            folder.images.firstMatch.tap()
        }
        XCTAssertTrue(openedFolder.waitForExistence(timeout: 5), app.debugDescription)
        capture("Selected folder in system picker", in: app)
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()

        let check = app.buttons.matching(NSPredicate(format: "label == %@", "Pack snacks")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 5), app.debugDescription)
        check.tap()
        XCTAssertEqual(check.value as? String, "Completed")
        capture("Existing folder after editing", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(check.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(check.value as? String, "Completed")
        settings.tap()
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, folderName)
        app.buttons["Use app storage"].tap()
        XCTAssertTrue(app.links["Linked note"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testFreshPeerInviteAndNoteHandoff() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let invite = environment["NOTES_PEER_REVIEW_INVITE"] else {
            throw XCTSkip("No isolated group peer fixture configured")
        }
        let reviewID = try XCTUnwrap(environment["NOTES_PEER_REVIEW_ID"])
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["HOUSEHOLD_NOTES_PEER_REVIEW"] = "1"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        app.buttons["Join a Group"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        capture("Join a group", in: app)
        let inviteURL = try XCTUnwrap(URL(string: invite))
        UIPasteboard.general.url = inviteURL
        let paste = app.buttons["Paste invite link"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 15))

        if let text = environment["NOTES_PEER_REVIEW_WRITE"] {
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            editor.tap()
            editor.typeText(text)
            XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
                .firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.images["waiting-to-share"].exists)
            if let markdownPath = environment["NOTES_PEER_REVIEW_KIND2_MARKDOWN"] {
                let handoff = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (try? String(contentsOfFile: markdownPath, encoding: .utf8))?.contains(text) == true
                }, object: nil)
                wait(for: [handoff], timeout: 15)
            }
        } else if let text = environment["NOTES_PEER_REVIEW_EXPECT"] {
            XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
                .firstMatch.waitForExistence(timeout: 15))
        }
        capture("Enrolled workspace", in: app)
    }

    @MainActor
    func testReadmeUnlinkedAppendixSwipeDrillInAndCheckboxToggling() throws {
        continueAfterFailure = false
        let reviewID = UUID().uuidString
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launch()

        // 1. Root /README.md opens as ONE real UITextView (zero UICollectionView, no New note/Search/Also in this folder)
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(app.collectionViews.count, 0)
        XCTAssertFalse(app.staticTexts["Also in this folder"].exists)
        XCTAssertFalse(app.buttons["New note"].exists)
        XCTAssertFalse(app.buttons["Search notes"].exists)
        let initialValue = editor.value as? String ?? ""
        XCTAssertTrue(initialValue.contains("Household Home"))
        XCTAssertTrue(initialValue.contains("Shampoo"))
        XCTAssertTrue(initialValue.contains("item1"))
        capture("Home README single UITextView", in: app)
        try audit(app)

        // 2. Checkbox 'Shampoo': 1-tap gutter button toggles completion immediately
        let shampooCheck = app.buttons.matching(NSPredicate(format: "label == %@", "Shampoo")).firstMatch
        XCTAssertTrue(shampooCheck.waitForExistence(timeout: 5))
        XCTAssertEqual(shampooCheck.value as? String, "Incomplete")
        shampooCheck.tap()
        XCTAssertEqual(shampooCheck.value as? String, "Completed")
        capture("Toggled Shampoo checkbox in one tap", in: app)

        // 3. Minimal keyboard toolbar (no Indent/Outdent/@/Create linked note) + far-right caret on focused list item
        editor.swipeUp()
        let bottomOfEditor = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        bottomOfEditor.tap()
        XCTAssertFalse(app.buttons["Indent"].exists)
        XCTAssertFalse(app.buttons["Outdent"].exists)
        XCTAssertFalse(app.buttons["Mention"].exists)
        XCTAssertFalse(app.buttons["keyboard-create-linked-note"].exists)

        // Create `* item2` -> far-right caret appears -> tapping creates /item2.md
        editor.typeText("\nitem2")
        let caret = app.buttons["list-item-caret"]
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        capture("Focused list item showing far-right caret", in: app)
        caret.tap()

        // 4. Inside /item2.md: back button shows parent ("Household Home"), write `* item 2 a` -> caret creates /item2/item-2-a.md
        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        let backButton = app.buttons["nav-back-button"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        let childEditor = app.textViews["Note text"]
        XCTAssertTrue(childEditor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            childEditor.tap()
        }
        childEditor.typeText("* item 2 a")
        XCTAssertTrue(caret.waitForExistence(timeout: 5))
        capture("Child file item2.md with focused item caret", in: app)
        caret.tap()

        // 5. Inside /item2/item-2-a.md: back button shows parent directory (`item2`), nav bar shows `item-2-a` with `item2` subtitle underneath
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        XCTAssertEqual(backButton.label, "item2")
        XCTAssertTrue(app.navigationBars.staticTexts["item-2-a"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.staticTexts["item2"].waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("Nested file item-2-a.md with parent directory back button and first-path subtitle", in: app)
        try audit(app)

        // 6. Navigate back up to item2.md and README.md -> verify links were saved cleanly
        backButton.tap()
        XCTAssertTrue(app.links["item 2 a"].firstMatch.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertTrue(app.links["item2"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSettingsInviteAndSaveFailureRecovery() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "invite-welcome"
        app.launch()

        XCTAssertTrue(app.navigationBars["Join a Group"].waitForExistence(timeout: 10))
        try audit(app)

        app.terminate()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "save-failure"
        app.launch()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("Unsaved draft")
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        try audit(app)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testAssigningAndClearingNoteMemberWithNativePicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "sample-workspace"
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ROSTER"] = "1"
        app.launch()

        let note = app.links["Linked note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        properties.tap()
        let picker = app.descendants(matching: .any)["assigned-to-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let member = app.buttons["Alex (Garden)"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        member.tap()
        XCTAssertTrue(picker.label.contains("Alex (Garden)") || picker.value as? String == "Alex (Garden)")
        capture("Native note assignment picker", in: app)
        picker.tap()
        let clear = app.buttons["Not set"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(picker.label.contains("Not set") || picker.value as? String == "Not set")
    }

    @MainActor
    func testSettingsDoneSavesDisplayNameAndCancelDiscardsChanges() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launch()

        let settings = app.buttons["Settings"]
        let bar = app.navigationBars["Settings"]
        let name = app.textFields["Display name"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save name"].exists)
        name.tap()
        name.typeText("Casey")
        capture("Display name with native Done", in: app)
        bar.buttons["Done"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Casey")
        name.tap()
        name.typeText(" Jones")
        bar.buttons["Cancel"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
        settings.tap()
        if !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Casey")
    }

    @MainActor
    func testCreateInviteUnlinkAndReopenNotes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_PEER_REVIEW"] = "1"
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let create = app.buttons["Create a Group"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        capture("Unlinked Settings", in: app)
        create.tap()
        let name = app.textFields["Group name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Collaboration")
        let person = app.textFields["Your name"]
        person.tap()
        person.typeText("Casey")
        capture("Create a group", in: app)
        app.navigationBars["Create a Group"].buttons["Create"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Private after unlink")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        settings.tap()
        let share = app.buttons["Invite someone"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        capture("Linked Settings", in: app)
        share.tap()
        let recipient = app.textFields["Recipient’s display name"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 5))
        recipient.tap()
        recipient.typeText("Jordan")
        app.navigationBars["Invite someone"].buttons["Create Invite"].tap()
        XCTAssertTrue(app.images["invite-qr-code"].waitForExistence(timeout: 5))
        capture("Invite QR code", in: app)
        app.navigationBars["Invite someone"].buttons["Settings"].tap()

        let unlink = app.buttons["Unlink This iPhone"]
        XCTAssertTrue(unlink.waitForExistence(timeout: 5))
        unlink.tap()
        let confirmation = app.alerts.buttons["Unlink This iPhone"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        capture("Unlink confirmation", in: app)
        confirmation.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Private after unlink"))
            .firstMatch.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        app.buttons["Join a Group"].tap()
        XCTAssertTrue(app.textFields["Invite link"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Paste invite link"].exists)
        capture("Join a group", in: app)
    }

    @MainActor
    private func audit(_ app: XCUIApplication) throws {
        let navBarFrame = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame : .zero
        try app.performAccessibilityAudit { issue in
            let isSystemToolbarDone = issue.element?.elementType == .button
                && issue.element?.label == "Done"
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection)
            let isSystemNavBarSubtitle = issue.auditType == .dynamicType
                && issue.element?.elementType == .staticText
                && !navBarFrame.isEmpty
                && issue.element.map { navBarFrame.intersects($0.frame) } == true
            let isSystemSearchField = issue.auditType == .textClipped
                && issue.element?.elementType == .searchField
            let isModalBackdropOCR = issue.element == nil
                && issue.compactDescription == "Potentially inaccessible text"
            return isSystemToolbarDone || isSystemNavBarSubtitle || isSystemSearchField || isModalBackdropOCR
        }
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
