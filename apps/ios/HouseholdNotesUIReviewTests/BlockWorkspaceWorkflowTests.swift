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
        XCTAssertTrue(app.buttons["linked-item-Loose note dropped in folder"].waitForExistence(timeout: 5))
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

        let checklist = app.buttons["checklist-row-Pack snacks"]
        XCTAssertTrue(checklist.waitForExistence(timeout: 5), app.debugDescription)
        checklist.tap()
        let check = app.buttons.matching(NSPredicate(format: "label == %@", "Pack snacks")).firstMatch
        XCTAssertEqual(check.value as? String, "Completed")
        capture("Existing folder after editing", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(check.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(check.value as? String, "Completed")
        settings.tap()
        XCTAssertEqual(app.staticTexts["current-notes-folder"].label, folderName)
        app.buttons["Use app storage"].tap()
        XCTAssertTrue(app.buttons["linked-item-Loose note dropped in folder"].waitForExistence(timeout: 5))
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

        // 1. Root /README.md opens as borderless Markdown with loose 3.md auto-linked as a bullet (no "Also in this folder")
        let autoLinkedLoose = app.buttons["linked-item-Loose note dropped in folder"]
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        var scrolled = false
        for _ in 0..<3 where !autoLinkedLoose.exists {
            list.swipeUp()
            scrolled = true
        }
        XCTAssertTrue(autoLinkedLoose.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Also in this folder"].exists)
        capture("Home README borderless Markdown with auto-linked 3.md", in: app)
        try audit(app)
        if scrolled {
            for _ in 0..<3 where !app.buttons["checklist-row-Shampoo"].isHittable {
                list.swipeDown()
            }
        }

        // 2. Unlinked checkbox 'Shampoo': 1-tap toggles completion immediately
        let shampooRow = app.buttons["checklist-row-Shampoo"]
        XCTAssertTrue(shampooRow.waitForExistence(timeout: 5))
        let shampooCheck = app.buttons.matching(NSPredicate(format: "label == %@", "Shampoo")).firstMatch
        XCTAssertEqual(shampooCheck.value as? String, "Incomplete")
        shampooRow.tap()
        XCTAssertEqual(shampooCheck.value as? String, "Completed")
        capture("Toggled Shampoo checkbox in one tap", in: app)

        // 3. Non-swipe linked-note creation on 'project1' -> back without typing leaves no link
        let project1 = app.textViews.matching(NSPredicate(format: "label == %@", "project1")).firstMatch
        XCTAssertTrue(project1.waitForExistence(timeout: 5))
        project1.tap()
        let createLinkBtn = app.buttons["keyboard-create-linked-note"]
        XCTAssertTrue(createLinkBtn.waitForExistence(timeout: 5))
        createLinkBtn.tap()
        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        capture("Lazy empty sub-note before typing", in: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(project1.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["linked-item-project1"].exists)

        // 4. Promote 'project1' again, write content, return -> promoted to linked item
        project1.tap()
        XCTAssertTrue(createLinkBtn.waitForExistence(timeout: 5))
        createLinkBtn.tap()
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            editor.tap()
        }
        editor.typeText("# project1\n- Child task inside project 1")
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        capture("Sub-note project1.md with written content", in: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 5. Workflowy-style inline expansion on 'project1' + per-device persistence across relaunch
        let linkedProject1 = app.buttons["linked-item-project1"]
        XCTAssertTrue(linkedProject1.waitForExistence(timeout: 5))
        let expandToggle = app.buttons["expand-toggle-project1"]
        XCTAssertTrue(expandToggle.waitForExistence(timeout: 5))
        expandToggle.tap()
        let inlineChild = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Child task inside project 1")).firstMatch
        XCTAssertTrue(inlineChild.waitForExistence(timeout: 5))
        capture("Inline Workflowy expansion of project1 inside README", in: app)
        try audit(app)

        // Relaunch with same reviewID -> per-device expansion state persists
        app.terminate()
        app.launch()
        XCTAssertTrue(inlineChild.waitForExistence(timeout: 10))

        // Collapse hides child without deleting data, and tapping link zooms directly into project1.md
        XCTAssertTrue(expandToggle.waitForExistence(timeout: 5))
        expandToggle.tap()
        XCTAssertTrue(inlineChild.waitForNonExistence(timeout: 5))

        linkedProject1.tap()
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Child task inside project 1")).firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // 6. Auto-linked loose note 3.md opens cleanly on tap (no New note / Search chrome on root note)
        XCTAssertFalse(app.buttons["New note"].exists)
        XCTAssertFalse(app.buttons["Search notes"].exists)
        for _ in 0..<3 where !autoLinkedLoose.exists {
            list.swipeUp()
        }
        XCTAssertTrue(autoLinkedLoose.waitForExistence(timeout: 5))
        autoLinkedLoose.tap()
        XCTAssertTrue(properties.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Appears automatically below README.")).firstMatch.waitForExistence(timeout: 5))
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

        let note = app.buttons["linked-item-Loose note dropped in folder"]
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
        try app.performAccessibilityAudit { issue in
            let isSystemToolbarDone = issue.element?.elementType == .button
                && issue.element?.label == "Done"
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection)
            let isSystemSearchField = issue.auditType == .textClipped
                && issue.element?.elementType == .searchField
            let isModalBackdropOCR = issue.element == nil
                && issue.compactDescription == "Potentially inaccessible text"
            return isSystemToolbarDone || isSystemSearchField || isModalBackdropOCR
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
