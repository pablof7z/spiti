import XCTest

final class NotesWorkflowTests: XCTestCase {
    @MainActor
    func testWriteAndReopenNote() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launch()

        let compose = app.buttons["New note"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No notes"].exists)
        let createButton = app.buttons["Create note"]
        XCTAssertTrue(createButton.exists)
        capture("Empty notes", in: app)
        try audit(app)

        createButton.tap()
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let dismissKeyboard = app.buttons["Dismiss keyboard"]
        XCTAssertTrue(dismissKeyboard.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons["Done"].exists)
        let text = "Weekend groceries\nOats and oranges"
        editor.typeText(text)
        XCTAssertEqual(editor.value as? String, text)
        capture("Writing a note", in: app)
        dismissKeyboard.tap()

        app.terminate()
        app.launch()
        let note = app.staticTexts["Weekend groceries"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Oats and oranges"].exists)
        capture("Notes list", in: app)
        try audit(app)

        let searchField = app.searchFields["Search notes"]
        if searchField.waitForExistence(timeout: 2) {
            searchField.tap()
            searchField.typeText("zzznomatch")
            XCTAssertFalse(note.exists)
            let closeSearch = app.buttons["close"]
            let cancelSearch = app.buttons["Cancel"]
            if closeSearch.exists {
                closeSearch.tap()
            } else if cancelSearch.exists {
                cancelSearch.tap()
            } else if app.buttons["Clear text"].exists {
                app.buttons["Clear text"].tap()
            }
            XCTAssertTrue(note.waitForExistence(timeout: 5))
        }

        note.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, text)
        let titleButton = app.buttons["note-title-button"]
        XCTAssertTrue(titleButton.waitForExistence(timeout: 5))
        XCTAssertEqual(titleButton.label, "Weekend groceries")
        capture("Reopened note", in: app)
        try audit(app)

        // Tapping the note title focuses the title line for direct editing.
        titleButton.tap()
        XCTAssertTrue(app.buttons["Dismiss keyboard"].waitForExistence(timeout: 5))
        app.buttons["Dismiss keyboard"].tap()

        returnToNotesListIfNeeded(in: app)
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let done = app.navigationBars.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Display name"].exists)
        let name = app.textFields["Display name"]
        let save = app.buttons["Save name"]
        XCTAssertTrue(name.exists)
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        capture("Empty display name", in: app)
        name.tap()
        name.typeText("Alex")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Name saved"].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        done.tap()

        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Display name"].exists)
        XCTAssertEqual(name.value as? String, "Alex")
        XCTAssertFalse(save.isEnabled)
        capture("Settings", in: app)
        try audit(app)
        done.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
    }

    @MainActor
    func testLiveSelectionWithNativeKeyboard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_LIVE"] = "1"
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_PEERS"] = "3"
        app.launch()

        let compose = app.buttons["New note"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        compose.tap()
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        capture("Editor without peers", in: app)

        if !app.keyboards.firstMatch.exists {
            editor.tap()
        }
        let initial = String(repeating: "Pick apples and pears for dinner. ", count: 4)
        editor.typeText(initial)
        let participant = app.buttons["People in note"]
        XCTAssertTrue(participant.waitForExistence(timeout: 5))
        XCTAssertEqual(participant.value as? String, "Pablo, you. Marina. Diego. Sofia")
        XCTAssertEqual(editor.value as? String, initial)
        capture("Marina with keyboard open", in: app)
        if UIDevice.current.userInterfaceIdiom != .pad {
            try audit(app)
        }

        editor.typeText("Today")
        XCTAssertEqual(editor.value as? String, initial + "Today")
        capture("Typing with a remote selection", in: app)
        if UIDevice.current.userInterfaceIdiom == .pad,
           app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
            try audit(app)
        }
        Thread.sleep(forTimeInterval: 5.2)
        XCTAssertTrue(participant.exists)
        capture("After the inline name fades", in: app)
        participant.tap()
        capture("People in note", in: app)
        let marina = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Marina")).firstMatch
        XCTAssertTrue(marina.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Pablo (you)")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Sofia")).firstMatch.exists)

        editor.tap()
        returnToNotesListIfNeeded(in: app)
        XCTAssertTrue(app.buttons["New note"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testInviteWelcomeAndShareInvite() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "invite-welcome"
        app.launch()

        XCTAssertTrue(app.staticTexts["Join Household Notes"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Scan invite QR code"].exists)
        XCTAssertTrue(app.buttons["Paste invite link"].exists)
        capture("Invite welcome", in: app)
        try audit(app)

        app.terminate()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "share-invite"
        app.launch()

        let recipientField = app.textFields["Recipient’s display name"]
        XCTAssertTrue(recipientField.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Recipient’s display name"].exists)
        recipientField.tap()
        recipientField.typeText("Marina\n")
        let createInvite = app.buttons["Create invite"]
        XCTAssertTrue(createInvite.waitForExistence(timeout: 5))
        createInvite.tap()
        let qr = app.images["Invite QR code for Marina"]
        XCTAssertTrue(qr.waitForExistence(timeout: 5))
        let shareLink = app.buttons["Share invite link"]
        if !shareLink.exists {
            app.swipeUp()
        }
        XCTAssertTrue(shareLink.waitForExistence(timeout: 5))
        capture("Share invite", in: app)
        try audit(app)
    }

    @MainActor
    func testSaveFailureRecovery() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_SCENARIO"] = "save-failure"
        app.launch()

        let createButton = app.buttons["Create note"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 10))
        createButton.tap()
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            editor.tap()
        }
        editor.typeText("Unsaved draft")
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Couldn’t save changes"].exists)
        XCTAssertEqual(editor.value as? String, "Unsaved draft")
        capture("Save failure recovery", in: app)
        if app.buttons["Dismiss keyboard"].exists {
            app.buttons["Dismiss keyboard"].tap()
        }
        try audit(app)

        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Unsaved draft")
    }

    @MainActor
    private func returnToNotesListIfNeeded(in app: XCUIApplication) {
        if !app.buttons["Settings"].exists {
            let back = app.navigationBars.buttons.firstMatch
            if back.exists {
                back.tap()
            }
        }
    }

    @MainActor
    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit { issue in
            // SwiftUI's system toolbar owns the Done button's text sizing and accessibility representation.
            let isSystemToolbarDone = issue.element?.elementType == .button
                && issue.element?.label == "Done"
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection)
            // UIKit's system UISearchBar owns internal search-field height inside iPad split-view sidebars.
            let isSystemSearchField = issue.auditType == .textClipped
                && issue.element?.elementType == .searchField
            // On iPad, form-sheet modals dim the split-view behind them; OCR flags that intentionally non-modal backdrop text with a nil element.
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
