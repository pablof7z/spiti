import XCTest

final class MarkdownWorkflowTests: XCTestCase {
    @MainActor
    func testWritesChecklistAndEditsProperties() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["HOUSEHOLD_NOTES_UI_REVIEW_ROSTER"] = "1"
        app.launch()

        let compose = app.buttons["New note"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        compose.tap()

        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists {
            editor.tap()
        }
        editor.typeText("Packing list\n")
        let bulletedList = app.buttons["Bulleted List"]
        XCTAssertTrue(bulletedList.waitForExistence(timeout: 5))
        let bold = app.buttons["Bold"]
        XCTAssertTrue(bold.waitForExistence(timeout: 5))
        let dismissKeyboard = app.buttons["Dismiss keyboard"]
        XCTAssertTrue(dismissKeyboard.exists)
        bulletedList.tap()
        // Return continues the bullet list; second item converts to checklist cleanly.
        editor.typeText("Light jacket\nWool socks\n")
        let checklist = app.buttons["Checklist"]
        XCTAssertTrue(checklist.waitForExistence(timeout: 5))
        checklist.tap()
        // Return continues the checklist with a fresh unchecked item; another Return exits cleanly.
        editor.typeText("Oats and almond milk for early breakfast\nPack chargers\n\n@Al")
        let garden = app.buttons["Alex (Garden)"].firstMatch
        if !garden.waitForExistence(timeout: 2) {
            app.buttons["Mention"].tap()
        }
        XCTAssertTrue(garden.waitForExistence(timeout: 5))
        capture("Keyboard toolbar and mention choices", in: app)
        garden.tap()
        XCTAssertTrue((editor.value as? String)?.contains("Oats") == true)
        XCTAssertTrue((editor.value as? String)?.contains("- [ ] Pack chargers") == true)
        let item = app.buttons.matching(identifier: "Checklist item").firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        XCTAssertEqual(item.value as? String, "Incomplete")
        item.tap()
        XCTAssertEqual(item.value as? String, "Completed")
        XCTAssertTrue((editor.value as? String)?.contains("Alex (Garden)") == true)
        editor.typeText("\n")
        XCTAssertTrue(bold.waitForExistence(timeout: 5))
        bold.tap()
        editor.typeText("Important")
        XCTAssertTrue((editor.value as? String)?.contains("**Important**") == true)
        capture("Checked item, bold text, and inserted mention", in: app)

        let properties = app.buttons["note-properties"]
        XCTAssertTrue(properties.isHittable)
        properties.tap()
        let creator = app.buttons["Created by"]
        XCTAssertTrue(creator.waitForExistence(timeout: 5))
        XCTAssertEqual(creator.value as? String, "Alex (Kitchen)")
        let assignee = app.buttons["Assigned to"]
        assignee.tap()
        XCTAssertTrue(garden.waitForExistence(timeout: 5))
        garden.tap()
        XCTAssertEqual(assignee.value as? String, "Alex (Garden)")

        capture("Properties people fields", in: app)
        let addProperty = app.buttons["Add Property"]
        scrollTo(addProperty, in: app)
        addProperty.tap()
        let key = app.textFields["property-key"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.tap()
        key.typeText("Trip")
        let value = app.descendants(matching: .any)["property-value"].firstMatch
        XCTAssertTrue(value.exists)
        value.tap()
        value.typeText("Athens")
        app.buttons["Save"].tap()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Trip")).firstMatch
        scrollTo(trip, in: app)
        capture("Properties with creator, assignee, and a custom field", in: app)
        try app.performAccessibilityAudit(for: .contrast)

        app.navigationBars["Properties"].buttons.firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("Packing list") == true)
        app.terminate()
        app.launch()

        let note = app.staticTexts["Packing list"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.tap()
        properties.tap()
        XCTAssertTrue(assignee.waitForExistence(timeout: 5))
        XCTAssertEqual(assignee.value as? String, "Alex (Garden)")
        scrollTo(trip, in: app)
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
