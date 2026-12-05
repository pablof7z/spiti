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
        capture("Empty notes", in: app)
        try app.performAccessibilityAudit()

        compose.tap()
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        let text = "Weekend groceries\nOats and oranges"
        editor.typeText(text)
        XCTAssertEqual(editor.value as? String, text)
        capture("Writing a note", in: app)

        app.terminate()
        app.launch()
        let note = app.staticTexts["Weekend groceries"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        capture("Notes list", in: app)
        try app.performAccessibilityAudit()

        note.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, text)
        capture("Reopened note", in: app)
        try app.performAccessibilityAudit()

        app.navigationBars.buttons.firstMatch.tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let name = app.textFields["Display name"]
        let save = app.buttons["Save name"]
        XCTAssertTrue(name.exists)
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        capture("Empty display name", in: app)
        name.tap()
        name.typeText("Alex")
        save.tap()
        XCTAssertTrue(app.staticTexts["Name saved"].waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Alex")
        capture("Settings", in: app)
        try app.performAccessibilityAudit { issue in
            // SwiftUI's system toolbar owns the Done button's text sizing.
            issue.auditType == .dynamicType
                && issue.element?.elementType == .button
                && issue.element?.label == "Done"
        }
        done.tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor
    func testLiveSelectionWithNativeKeyboard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_LIVE"] = "1"
        app.launch()
        app.buttons["New note"].tap()
        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        capture("Editor without peers", in: app)
        editor.tap()
        let initial = String(repeating: "Pick apples and pears for dinner. ", count: 4)
        editor.typeText(initial)
        let participant = app.buttons["People in note"]
        XCTAssertTrue(participant.waitForExistence(timeout: 5))
        XCTAssertEqual(participant.value as? String, "Pablo, you. Marina")
        XCTAssertEqual(editor.value as? String, initial)
        capture("Marina with keyboard open", in: app)
        editor.typeText("Today")
        XCTAssertEqual(editor.value as? String, initial + "Today")
        capture("Typing with a remote selection", in: app)
        Thread.sleep(forTimeInterval: 5.2)
        XCTAssertTrue(participant.exists)
        capture("After the inline name fades", in: app)
        participant.tap()
        capture("People in note", in: app)
        let marina = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Marina")).firstMatch
        XCTAssertTrue(marina.waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Pablo (you)")).firstMatch.exists)
        editor.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["New note"].waitForExistence(timeout: 5))
    }

}
