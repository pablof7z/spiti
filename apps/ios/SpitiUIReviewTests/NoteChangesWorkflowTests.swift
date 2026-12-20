import UIKit
import XCTest

final class NoteChangesWorkflowTests: XCTestCase {
    @MainActor
    func testConfiguredTitlePropertiesAreVisible() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "title-properties"
        app.launch()

        let summary = app.staticTexts["document-title-properties"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(summary.label.contains("Phase: implementation"))
        XCTAssertTrue(summary.label.contains("status: open"))
        XCTAssertTrue(summary.label.contains("Updated by: Alex"))
        XCTAssertFalse(summary.label.contains("internal-note"))
        capture("Document title properties", in: app)

        let actions = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        let settings = app.buttons["note-settings-action"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let titleSettings = app.buttons["folder-title-properties"].firstMatch
        XCTAssertTrue(titleSettings.waitForExistence(timeout: 5))
        titleSettings.tap()
        let status = app.switches["title-property-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        capture("Folder title property settings", in: app)
        for _ in 0..<4 where !status.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(status.isHittable)
        XCTAssertEqual(status.value as? String, "1")
        // SwiftUI exposes the whole row as a switch. Tap the trailing control.
        status.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let switchIsOff = NSPredicate(format: "value == %@", "0")
        expectation(for: switchIsOff, evaluatedWith: status)
        waitForExpectations(timeout: 5)

        let close = app.buttons["path-settings-close"].firstMatch
        if !close.exists {
            app.navigationBars["Show under title"].buttons.firstMatch.tap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let statusIsHidden = NSPredicate(format: "NOT (label CONTAINS %@)", "status:")
        expectation(for: statusIsHidden, evaluatedWith: summary)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(summary.label.contains("Phase: implementation"))
        capture("Document title after removing status", in: app)
    }

    @MainActor
    func testChangesTimelineDiffFullNoteAndRestoreFlow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "changes-showcase"
        app.launch()

        let currentTodo = app.textFields.matching(
            NSPredicate(format: "value == %@", "Confirm Maria for Thursday at 10am")
        ).firstMatch
        XCTAssertTrue(currentTodo.waitForExistence(timeout: 10), app.debugDescription)

        openChangesFromSettings(app, captureSettings: true)

        // Timeline screen
        let changesNavTitle = app.navigationBars["Changes"]
        XCTAssertTrue(changesNavTitle.waitForExistence(timeout: 5), app.debugDescription)
        let row0 = app.buttons["change-row-0"].firstMatch
        let row1 = app.buttons["change-row-1"].firstMatch
        let row2 = app.buttons["change-row-2"].firstMatch
        XCTAssertTrue(row0.waitForExistence(timeout: 5), app.debugDescription)
        capture("Changes - Timeline grouped by day", in: app)
        try audit(app)
        if !row1.isHittable { app.swipeUp() }
        XCTAssertTrue(row1.waitForExistence(timeout: 5), app.debugDescription)
        if !row2.exists { app.swipeUp() }
        XCTAssertTrue(row2.exists)

        // Tap Alex's earlier version -> defaults to Changes (diff) view
        if !row1.isHittable { app.swipeDown() }
        row1.tap()
        let diffView = app.descendants(matching: .any)["change-diff-view"].firstMatch
        let modePicker = app.segmentedControls["change-view-mode-picker"].firstMatch
        XCTAssertTrue(modePicker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(diffView.waitForExistence(timeout: 5), app.debugDescription)
        capture("Changes - Detail diff view", in: app)
        try audit(app)

        // Switch segmented control to Full Note
        let fullNoteSegment = modePicker.buttons["Full Note"]
        XCTAssertTrue(fullNoteSegment.waitForExistence(timeout: 5), app.debugDescription)
        fullNoteSegment.tap()
        let fullView = app.descendants(matching: .any)["change-full-note-view"].firstMatch
        XCTAssertTrue(fullView.waitForExistence(timeout: 5), app.debugDescription)
        capture("Changes - Detail full note view", in: app)
        try audit(app)

        // Restore this version (scroll down when accessibility text places it inline at bottom)
        let restoreButton = app.buttons["restore-version-button"].firstMatch
        for _ in 0..<4 where !(restoreButton.exists && restoreButton.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 5), app.debugDescription)
        restoreButton.tap()

        let confirmRestore = app.buttons["Restore Version"].firstMatch
        XCTAssertTrue(confirmRestore.waitForExistence(timeout: 5), app.debugDescription)
        confirmRestore.tap()

        // Sheet dismisses and the note shows restored content.
        let restoredTodo = app.textFields.matching(
            NSPredicate(format: "value == %@", "Call Maria about the kitchen sink")
        ).firstMatch
        XCTAssertTrue(restoredTodo.waitForExistence(timeout: 5), app.debugDescription)
        capture("Changes - Editor after restore", in: app)

        // Reopen Changes and confirm the new Restored entry is at the top
        openChangesFromSettings(app, captureSettings: false)
        XCTAssertTrue(changesNavTitle.waitForExistence(timeout: 5))
        let restoredRow = app.buttons["change-row-0"].firstMatch
        XCTAssertTrue(restoredRow.waitForExistence(timeout: 5))
        XCTAssertTrue(restoredRow.label.contains("Restored"), "Expected Restored badge in row label: \(restoredRow.label)")
        capture("Changes - Timeline after restore", in: app)

        changesNavTitle.buttons.firstMatch.tap()
        let closeSettings = app.buttons["path-settings-close"]
        XCTAssertTrue(closeSettings.waitForExistence(timeout: 5))
        closeSettings.tap()
        XCTAssertTrue(restoredTodo.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openChangesFromSettings(_ app: XCUIApplication, captureSettings: Bool) {
        let actionsButton = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(actionsButton.waitForExistence(timeout: 5), app.debugDescription)
        actionsButton.tap()

        let settingsButton = app.buttons["note-settings-action"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5), app.debugDescription)
        let changesButton = app.buttons["note-changes"].firstMatch
        XCTAssertFalse(changesButton.exists)
        if captureSettings { capture("Changes - Note Actions menu", in: app) }
        settingsButton.tap()

        XCTAssertTrue(changesButton.waitForExistence(timeout: 5), app.debugDescription)
        if captureSettings {
            capture("Changes - Page Settings", in: app)
        }
        changesButton.tap()
    }

    @MainActor
    private func audit(
        _ app: XCUIApplication,
        types: XCUIAccessibilityAuditType = [.hitRegion, .sufficientElementDescription, .elementDetection]
    ) throws {
        let navBarFrame = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame : .zero
        let tabBarFrame = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame : .zero
        try app.performAccessibilityAudit(for: types) { issue in
            let isSystemToolbarDone = issue.element?.elementType == .button
                && (issue.element?.label == "Done" || issue.element?.label == "Cancel")
                && (issue.auditType == .dynamicType
                    || issue.auditType == .sufficientElementDescription
                    || issue.auditType == .elementDetection)
            let isSystemNavBarBack = issue.element?.elementType == .button
                && !navBarFrame.isEmpty
                && issue.element.map { navBarFrame.intersects($0.frame) } == true
                && (issue.auditType == .dynamicType || issue.auditType == .hitRegion)
            let tabEdgeFadeZone = tabBarFrame.isEmpty ? .zero : tabBarFrame.insetBy(dx: 0, dy: -44)
            let isBehindFloatingTabBar = (issue.auditType == .contrast
                && !tabEdgeFadeZone.isEmpty
                && (issue.element.map { !$0.exists || tabEdgeFadeZone.intersects($0.frame) } ?? true))
                || (issue.auditType == .dynamicType
                    && !tabBarFrame.isEmpty
                    && issue.element.map { tabBarFrame.intersects($0.frame) } == true)
            let isModalBackdropOCR = issue.element == nil
                && issue.compactDescription == "Potentially inaccessible text"
            let isSegmentedControlSystem = issue.element?.elementType == .segmentedControl
                && issue.auditType == .dynamicType
            return isSystemToolbarDone || isSystemNavBarBack || isBehindFloatingTabBar || isModalBackdropOCR || isSegmentedControlSystem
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
