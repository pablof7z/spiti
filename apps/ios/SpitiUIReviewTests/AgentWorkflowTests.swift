import XCTest

final class AgentWorkflowTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAgentShowcaseSessionsChatNoteLinkAndAccessibility() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "agent-showcase"
        app.launch()

        // Locate Agent destination (iPad/Mac sidebar or compact iPhone tree sheet via centered scope header).
        let sidebarAgent = app.cells["sidebar-agent"]
        let scopeTitleButton = app.buttons["scope-title-button"]
        if sidebarAgent.waitForExistence(timeout: 2) {
            sidebarAgent.tap()
        } else if scopeTitleButton.waitForExistence(timeout: 5) {
            scopeTitleButton.tap()
            let treeSheetAgent = app.buttons["tree-sheet-agent"]
            XCTAssertTrue(treeSheetAgent.waitForExistence(timeout: 5), "Expected Agent row in compact tree sheet")
            treeSheetAgent.tap()
        } else {
            XCTFail("Agent destination not found in sidebar or compact tree sheet")
        }

        let sessionsList = app.collectionViews["agent-sessions-list"]
        let sessionsTable = app.tables["agent-sessions-list"]
        XCTAssertTrue(
            sessionsList.waitForExistence(timeout: 5) || sessionsTable.waitForExistence(timeout: 5),
            "Expected Agent sessions list to appear"
        )

        let firstSession = app.buttons["agent-session-row-11111111-1111-1111-1111-111111111111"]
        XCTAssertTrue(firstSession.waitForExistence(timeout: 5))
        capture("agent-sessions-list", in: app)
        try audit(app)
        firstSession.tap()

        let composer = app.textFields["agent-composer-field"]
        let composerView = app.textViews["agent-composer-field"]
        XCTAssertTrue(
            composer.waitForExistence(timeout: 5) || composerView.waitForExistence(timeout: 5),
            "Expected Agent chat composer to appear"
        )

        let noteChip = app.buttons["agent-note-chip-projects/kitchen.md"]
        XCTAssertTrue(noteChip.waitForExistence(timeout: 5), "Expected tappable edited note link chip")
        capture("agent-chat-view", in: app)
        try audit(app)

        // Tap edited note chip and verify navigation opens Kitchen note.
        noteChip.tap()
        let kitchenTitle = app.staticTexts["Kitchen"]
        XCTAssertTrue(kitchenTitle.waitForExistence(timeout: 5) || app.textViews.firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    private func audit(
        _ app: XCUIApplication,
        types: XCUIAccessibilityAuditType = .all
    ) throws {
        guard #available(iOS 17.0, *) else { return }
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
