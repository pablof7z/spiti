import UIKit
import XCTest

final class NoteChangesWorkflowTests: XCTestCase {
    @MainActor
    func testChangesTimelineDiffFullNoteAndRestoreFlow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "changes-showcase"
        app.launch()

        let editor = app.textViews["Note text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue((editor.value as? String)?.contains("Confirm Maria for Thursday at 10am") == true)

        // Open [...] -> Changes
        let actionsButton = app.buttons["note-actions"].firstMatch
        XCTAssertTrue(actionsButton.waitForExistence(timeout: 5), app.debugDescription)
        openChangesFromMenu(app, actionsButton: actionsButton, captureMenu: true)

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

        // Sheet dismisses and editor shows restored content
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        let restoredPredicate = NSPredicate(format: "value CONTAINS %@", "Call Maria about the kitchen sink")
        expectation(for: restoredPredicate, evaluatedWith: editor)
        waitForExpectations(timeout: 5)
        capture("Changes - Editor after restore", in: app)

        // Reopen Changes and confirm the new Restored entry is at the top
        openChangesFromMenu(app, actionsButton: actionsButton, captureMenu: false)
        XCTAssertTrue(changesNavTitle.waitForExistence(timeout: 5))
        let restoredRow = app.buttons["change-row-0"].firstMatch
        XCTAssertTrue(restoredRow.waitForExistence(timeout: 5))
        XCTAssertTrue(restoredRow.label.contains("Restored"), "Expected Restored badge in row label: \(restoredRow.label)")
        capture("Changes - Timeline after restore", in: app)

        let doneButton = app.buttons["changes-done-button"].firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 5))
        doneButton.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openChangesFromMenu(
        _ app: XCUIApplication,
        actionsButton: XCUIElement,
        captureMenu: Bool
    ) {
        actionsButton.tap()
        let changesButton = app.buttons["note-changes"].firstMatch
        let menuCollection = app.collectionViews
            .containing(.button, identifier: "note-lock-toggle")
            .firstMatch
        for _ in 0..<3 {
            if changesButton.waitForExistence(timeout: 1.5), changesButton.isHittable {
                break
            }
            if menuCollection.exists {
                let start = menuCollection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                let end = menuCollection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(changesButton.waitForExistence(timeout: 5), app.debugDescription)
        if captureMenu {
            capture("Changes - Note Actions menu", in: app)
        }
        changesButton.tap()
        let changesNavTitle = app.navigationBars["Changes"]
        if !changesNavTitle.waitForExistence(timeout: 3), changesButton.exists {
            changesButton.tap()
        }
    }

    @MainActor
    private func audit(
        _ app: XCUIApplication,
        types: XCUIAccessibilityAuditType = .all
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
