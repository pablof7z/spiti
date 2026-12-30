#if canImport(AppKit)
import AppKit
import CoreFoundation
#elseif canImport(UIKit)
import UIKit
#endif
import XCTest

/// Black-box BDD XCUITest scenarios exercising Spiti+'s unified Omnibar end-to-end on Mac Catalyst.
final class OmnibarBDDWorkflowTests: XCTestCase {

    // MARK: - Helpers

    @MainActor
    private func makeApplication() -> XCUIApplication {
        #if os(macOS)
        let testBundleURL = Bundle(for: OmnibarBDDWorkflowTests.self).bundleURL
        let productsDir = testBundleURL
            .deletingLastPathComponent() // PlugIns
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Runner.app
            .deletingLastPathComponent() // Debug
            .deletingLastPathComponent() // Products
        let catalystApp = productsDir
            .appendingPathComponent("Debug-maccatalyst", isDirectory: true)
            .appendingPathComponent("Spiti.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: catalystApp.path) {
            return XCUIApplication(url: catalystApp)
        }
        return XCUIApplication(bundleIdentifier: "app.pfer.spiti")
        #else
        return XCUIApplication()
        #endif
    }

    @MainActor
    private func launchSidebarShowcase(
        unlinkedCommands: Bool = false,
        deletedCommandPin: Bool = false
    ) -> XCUIApplication {
        continueAfterFailure = false
        let app = makeApplication()
        let reviewID = UUID().uuidString
        app.launchEnvironment["SPITI_UI_REVIEW_ID"] = reviewID
        app.launchEnvironment["SPITI_UI_REVIEW_SCENARIO"] = "sidebar-showcase"
        if unlinkedCommands {
            app.launchEnvironment["SPITI_UI_REVIEW_UNLINKED_COMMANDS"] = "1"
        }
        if deletedCommandPin {
            app.launchEnvironment["SPITI_UI_REVIEW_DELETED_COMMAND_PIN"] = "1"
        }
        app.launchArguments = ["--ui-review-id", reviewID, "--ui-review-scenario", "sidebar-showcase"]
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        let projectsRow = app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch
        XCTAssertTrue(projectsRow.waitForExistence(timeout: 15), app.debugDescription)
        return app
    }

    @MainActor
    private func activateElement(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    #if os(macOS)
    private var nextCapture = 1
    #endif

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication, pinSettings: Bool = false) {
        #if os(macOS)
        guard let reviewID = app.launchEnvironment["SPITI_UI_REVIEW_ID"], UUID(uuidString: reviewID) != nil else {
            XCTFail("Missing synthetic workspace identifier for \(name)")
            return
        }
        let arrived = XCTestExpectation(description: "App captured \(name)")
        let observer = Unmanaged.passUnretained(arrived).toOpaque()
        let request = pinSettings ? "capture-pin-settings" : "capture"
        let notification = CFNotificationName(rawValue: "app.pfer.spiti.ui-review.\(request).\(reviewID)" as CFString)
        let acknowledgment = CFNotificationName(rawValue: "app.pfer.spiti.ui-review.captured.\(reviewID)" as CFString)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            Unmanaged<XCTestExpectation>.fromOpaque(observer).takeUnretainedValue().fulfill()
        }, acknowledgment.rawValue, nil, .deliverImmediately)
        defer { CFNotificationCenterRemoveObserver(center, observer, acknowledgment, nil) }
        CFNotificationCenterPostNotification(center, notification, nil, nil, true)
        guard XCTWaiter.wait(for: [arrived], timeout: 5) == .completed else {
            XCTFail("Synthetic app window did not produce \(name)")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiUIReview", isDirectory: true)
            .appendingPathComponent(reviewID, isDirectory: true)
            .appendingPathComponent("review-window-\(nextCapture).png")
        guard let data = try? Data(contentsOf: url) else {
            XCTFail("Could not read the app-rendered image for \(name)")
            return
        }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        nextCapture += 1
        attachment.name = "App-rendered Omnibar - \(name)"
        #else
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        #endif
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func openOmnibar(in app: XCUIApplication) -> XCUIElement {
        app.typeKey("p", modifierFlags: .command)
        let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
        XCTAssertTrue(modal.waitForExistence(timeout: 5), "Omnibar modal failed to open.\n\(app.debugDescription)")
        let input = app.textFields["launcher-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Omnibar search input failed to appear.\n\(app.debugDescription)")
        return input
    }

    @MainActor
    private func dismissOmnibar(in app: XCUIApplication) {
        let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
        for _ in 0..<4 where modal.exists {
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
            if modal.waitForNonExistence(timeout: 1.5) {
                return
            }
        }
        XCTAssertFalse(modal.exists, "Omnibar modal should be dismissed.\n\(app.debugDescription)")
    }

    @MainActor
    private func pressKey(_ key: XCUIKeyboardKey, modifiers: XCUIElement.KeyModifierFlags = [], in app: XCUIApplication) {
        app.typeKey(key.rawValue, modifierFlags: modifiers)
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 5,
        message: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    @MainActor
    private func optionRow(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["launcher-option-row-\(id)"].firstMatch
    }

    @MainActor
    private func isRowSelected(_ element: XCUIElement) -> Bool {
        element.isSelected
    }

    @MainActor
    private func collectDescendantLabels(of container: XCUIElement) -> [String] {
        var labels: [String] = []
        let texts = container.staticTexts.allElementsBoundByIndex
        for el in texts where el.exists {
            let trimmed = el.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                labels.append(trimmed)
            }
        }
        return labels
    }

    @MainActor
    private func pasteString(_ value: String, into app: XCUIApplication) {
        #if canImport(AppKit)
        let pb = NSPasteboard.general
        let previous = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(value, forType: .string)
        app.typeKey("v", modifierFlags: .command)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        pb.clearContents()
        if let previous {
            pb.setString(previous, forType: .string)
        }
        #elseif canImport(UIKit)
        let previous = UIPasteboard.general.string
        UIPasteboard.general.string = value
        app.typeKey("v", modifierFlags: .command)
        if let previous {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            UIPasteboard.general.string = previous
        }
        #endif
    }

    // MARK: - Scenario 1: Temporal Back Stack

    @MainActor
    func testScenario1TemporalBackStackPreservesRootAndSelection() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst Omnibar keyboard navigation.")
        #else
        // Given a workspace with nested notes (Projects › Project 1 › Tile samples)
        let app = launchSidebarShowcase()

        // When opening Cmd+P at root and moving selection down to nested note "Tile samples"
        _ = openOmnibar(in: app)
        let viewSwitcher = app.descendants(matching: .any)["launcher-view-switcher"].firstMatch
        XCTAssertTrue(viewSwitcher.waitForExistence(timeout: 3), app.debugDescription)

        let tileRowPredicate = NSPredicate(format: "label CONTAINS[c] 'Tile samples'")
        let tileNoteRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-note")
            .containing(tileRowPredicate)
            .firstMatch
        XCTAssertTrue(tileNoteRow.waitForExistence(timeout: 5), app.debugDescription)

        for _ in 0..<20 where !tileNoteRow.isSelected {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        }
        XCTAssertTrue(tileNoteRow.isSelected, "Tile samples must be highlighted before drilling in.\n\(app.debugDescription)")
        capture("Omnibar Root List Nested Note Highlighted", in: app)

        // And pressing Right Arrow to enter Path Actions for Tile samples
        pressKey(.rightArrow, in: app)
        let breadcrumbs = app.descendants(matching: .any)["launcher-scope-breadcrumbs"].firstMatch
        XCTAssertTrue(breadcrumbs.waitForExistence(timeout: 5), "Expected Path Actions scope breadcrumbs.\n\(app.debugDescription)")
        XCTAssertFalse(viewSwitcher.exists)

        // Then Path Actions lists "Open" first
        let firstActionRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .element(boundBy: 0)
        XCTAssertTrue(firstActionRow.waitForExistence(timeout: 5), app.debugDescription)
        let firstActionLabels = collectDescendantLabels(of: firstActionRow)
        XCTAssertTrue(
            firstActionLabels.contains(where: { $0 == "Open" }) || firstActionRow.label.hasPrefix("Open"),
            "Open must be the first Path Action, got labels=\(firstActionLabels) label='\(firstActionRow.label)'"
        )
        capture("Omnibar Nested Note Path Actions", in: app)

        // When pressing Left Arrow
        pressKey(.leftArrow, in: app)

        // Then the Omnibar returns straight to the root list (not scoped to parent Project 1)
        // with "Tile samples" still highlighted
        XCTAssertTrue(viewSwitcher.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(breadcrumbs.exists, "Left Arrow must return to root instead of scoping to parent folder.")
        waitUntil(timeout: 3, message: "Tile samples must remain highlighted after popping back.\n\(app.debugDescription)") {
            self.isRowSelected(tileNoteRow)
        }

        // Confirm pressing Return opens Tile samples directly
        pressKey(.return, in: app)
        let tileBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Compare matte vs glossy finish.")).firstMatch
        XCTAssertTrue(tileBody.waitForExistence(timeout: 5), app.debugDescription)
        #endif
    }

    // MARK: - Scenario 2: First-Responder Trap & Fixed Header Height

    @MainActor
    func testScenario2FirstResponderTrapAndFixedHeaderHeight() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst Omnibar first-responder and header-height invariants.")
        #else
        // Given the note editor behind the Omnibar is focused
        let app = launchSidebarShowcase()
        let projectsRow = app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch
        activateElement(projectsRow)
        let noteEditor = app.textViews.matching(
            NSPredicate(format: "value CONTAINS %@", "Active household projects.")
        ).firstMatch
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 10), app.debugDescription)
        activateElement(noteEditor)
        let editorValueBefore = (noteEditor.value as? String) ?? ""

        // When opening Cmd+P and capturing the root search header height above the divider
        _ = openOmnibar(in: app)
        let modal = app.descendants(matching: .any)["launcher-modal"].firstMatch
        let rootList = modal.collectionViews.firstMatch
        XCTAssertTrue(rootList.waitForExistence(timeout: 5), app.debugDescription)
        let rootHeaderHeight = rootList.frame.minY - modal.frame.minY
        XCTAssertGreaterThan(rootHeaderHeight, 40)
        capture("Omnibar Root Search Header", in: app)

        // And selecting Open then pressing Right Arrow to enter parameter list
        app.typeText(">Open")
        let openCmdRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Open' OR label BEGINSWITH 'Open,'"))
            .firstMatch
        XCTAssertTrue(openCmdRow.waitForExistence(timeout: 5), app.debugDescription)
        waitUntil(timeout: 3, message: "Open row must be selected before drilling in.\n\(app.debugDescription)") {
            openCmdRow.isSelected
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        pressKey(.rightArrow, in: app)

        let previewBar = app.descendants(matching: .any)["launcher-command-preview-bar"].firstMatch
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5), app.debugDescription)
        let optionsList = app.descendants(matching: .any)["launcher-options-list"].firstMatch
        XCTAssertTrue(optionsList.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Open Preview Header", in: app)

        // Then preview header height above the divider matches root search header height within 2pt
        let previewHeaderHeight = optionsList.frame.minY - modal.frame.minY
        XCTAssertEqual(
            previewHeaderHeight,
            rootHeaderHeight,
            accuracy: 2.0,
            "Preview header height (\(previewHeaderHeight)) must match root search header height (\(rootHeaderHeight)) within 2pt."
        )

        // And pressing Down Arrow ONCE immediately moves selection from row 1 (Path or URI) to row 2 (Target)
        // without leaking keystrokes to the editor behind it
        let targetRow = optionRow("option.param.disposition", in: app)
        XCTAssertTrue(targetRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.downArrow, in: app)
        waitUntil(timeout: 3, message: "First Down Arrow must highlight Target row immediately.\n\(app.debugDescription)") {
            self.isRowSelected(targetRow)
        }

        // Pressing Right Arrow confirms Target (not Path or URI) is the active selection
        pressKey(.rightArrow, in: app)
        XCTAssertTrue(
            optionRow("param.choice.disposition.split-right", in: app).waitForExistence(timeout: 5),
            "Target picker must open when drilling in after a single Down Arrow.\n\(app.debugDescription)"
        )
        dismissOmnibar(in: app)
        XCTAssertEqual((noteEditor.value as? String) ?? "", editorValueBefore, "Editor text behind Omnibar must remain untouched.")
        #endif
    }

    // MARK: - Scenario 3: URL Open With Inline Split Sizing & Active-Value Highlight

    @MainActor
    func testScenario3URLOpenWithInlineSplitSizingAndActiveValueHighlight() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst URL split-sizing and web pane flow.")
        #else
        // Given a clean workspace
        let app = launchSidebarShowcase()

        // When opening Cmd+P, typing google.com, and pressing Right Arrow on Open in Spiti+ Browser
        _ = openOmnibar(in: app)
        app.typeText("google.com")
        let browserRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Open in Spiti+ Browser'"))
            .firstMatch
        XCTAssertTrue(browserRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        // Drill into Target -> Split Right -> custom 30%
        let targetParamRow = optionRow("option.param.disposition", in: app)
        XCTAssertTrue(targetParamRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.downArrow, in: app)
        waitUntil(timeout: 3, message: "Target row must be selected.\n\(app.debugDescription)") {
            self.isRowSelected(targetParamRow)
        }
        pressKey(.rightArrow, in: app)

        let splitRightRow = optionRow("param.choice.disposition.split-right", in: app)
        XCTAssertTrue(splitRightRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 where !isRowSelected(splitRightRow) {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(isRowSelected(splitRightRow), app.debugDescription)
        pressKey(.rightArrow, in: app)

        let splitSize30 = optionRow("param.splitsize.disposition.right.30%", in: app)
        app.typeText("30%")
        XCTAssertTrue(splitSize30.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Then the preview shows Open, google.com, Split Right, 30% with flat Return button
        let previewBar = app.descendants(matching: .any)["launcher-command-preview-bar"].firstMatch
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5), app.debugDescription)
        let uriPill = app.descendants(matching: .any)["launcher-preview-value-uri"].firstMatch
        let kindChip = app.descendants(matching: .any)["launcher-preview-chip-disposition.kind"].firstMatch
        let sizeChip = app.descendants(matching: .any)["launcher-preview-chip-disposition.size"].firstMatch
        let runButton = app.buttons["launcher-command-run-button"].firstMatch
        XCTAssertTrue(uriPill.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(kindChip.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(sizeChip.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(runButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(uriPill.label.contains("google.com"), "Expected google.com pill, got '\(uriPill.label)'")
        XCTAssertTrue(kindChip.label.contains("Split Right"), "Expected Split Right chip, got '\(kindChip.label)'")
        XCTAssertTrue(sizeChip.label.contains("30%"), "Expected 30% chip, got '\(sizeChip.label)'")
        capture("Omnibar URL Split 30 Preview", in: app)

        // When reopening Target
        XCTAssertTrue(isRowSelected(targetParamRow), app.debugDescription)
        pressKey(.rightArrow, in: app)
        XCTAssertTrue(splitRightRow.waitForExistence(timeout: 5), app.debugDescription)

        // Then Split Right is highlighted directly with no synthetic Default reset row and no checkmark
        waitUntil(timeout: 3, message: "Reopening Target must highlight Split Right.\n\(app.debugDescription)") {
            self.isRowSelected(splitRightRow)
        }
        let resetRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-option-row-param.clear.'"))
            .firstMatch
        XCTAssertFalse(resetRow.exists, "Synthetic Default reset row must not appear in Target picker.")
        let checkmarkInPicker = app.descendants(matching: .any)["launcher-options-list"]
            .images.matching(NSPredicate(format: "label CONTAINS[c] 'checkmark'"))
            .firstMatch
        XCTAssertFalse(checkmarkInPicker.exists, "Target picker must not render checkmarks.")
        capture("Omnibar URL Target Reopened", in: app)

        // Return to parameter list so 30% split size stays bound, then execute with Cmd+Return
        pressKey(.leftArrow, in: app)
        XCTAssertTrue(sizeChip.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, modifiers: .command, in: app)

        // Then the Omnibar closes and the built-in web pane opens in a split pane
        XCTAssertTrue(app.descendants(matching: .any)["launcher-modal"].firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        let webLocation = app.descendants(matching: .any)["web-pane-location-bar"].firstMatch
        XCTAssertTrue(webLocation.waitForExistence(timeout: 10), "Expected web pane location bar to open.\n\(app.debugDescription)")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10), "Expected WKWebView to mount in split pane.\n\(app.debugDescription)")
        let locationValue = (webLocation.value as? String) ?? webLocation.label
        XCTAssertTrue(locationValue.localizedCaseInsensitiveContains("google"), "Expected Google URL in web pane, got '\(locationValue)'")
        #endif
    }

    // MARK: - Scenario 4: Open [path or URI] Live Path List + Typed URI

    @MainActor
    func testScenario4OpenPathOrURILivePathListAndTypedURI() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst Open [path or URI] picker.")
        #else
        // Given a workspace with rich nested notes
        let app = launchSidebarShowcase()

        // When selecting Open and drilling into Path or URI
        _ = openOmnibar(in: app)
        app.typeText(">Open")
        let openCmdRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Open' OR label BEGINSWITH 'Open,'"))
            .firstMatch
        XCTAssertTrue(openCmdRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        let uriParamRow = optionRow("option.param.uri", in: app)
        XCTAssertTrue(uriParamRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        // Then rich workspace path rows appear with zero raw slash-prefixed strings
        let optionsList = app.descendants(matching: .any)["launcher-options-list"].firstMatch
        XCTAssertTrue(optionsList.waitForExistence(timeout: 5), app.debugDescription)
        let tileChoice = optionRow("param.choice.uri./projects/project-1/tile-samples", in: app)
        XCTAssertTrue(tileChoice.waitForExistence(timeout: 5), "Expected rich path row for Tile samples.\n\(app.debugDescription)")

        let visibleLabels = collectDescendantLabels(of: optionsList)
        let rawSlashLabels = visibleLabels.filter { $0.hasPrefix("/") }
        XCTAssertTrue(rawSlashLabels.isEmpty, "Path or URI picker must not render raw slash paths, found: \(rawSlashLabels)")
        capture("Omnibar Open Path Or URI List", in: app)

        // When typing google.com + Return
        app.typeText("google.com")
        let googleChoice = optionRow("param.choice.uri.https://google.com", in: app)
        XCTAssertTrue(googleChoice.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Then google.com binds into the live command preview
        let uriPill = app.descendants(matching: .any)["launcher-preview-value-uri"].firstMatch
        XCTAssertTrue(uriPill.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(uriPill.label.contains("google.com"), "Expected google.com bound in preview, got '\(uriPill.label)'")
        #endif
    }

    // MARK: - Scenario 5: Canonical Path Parameter, Leaf-Only Pill, Untruncated Verb

    @MainActor
    func testScenario5NewViewCanonicalPathLeafPillAndUntruncatedVerb() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst New View Path picker and preview.")
        #else
        // Given a workspace with nested notes
        let app = launchSidebarShowcase()

        // When selecting New View and pressing Right Arrow
        _ = openOmnibar(in: app)
        app.typeText(">New View")
        let newViewRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'New View' OR label BEGINSWITH 'New View,'"))
            .firstMatch
        XCTAssertTrue(newViewRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        // Then the directory parameter is labeled "Path" (never "Folder")
        let pathParamRow = optionRow("option.param.directory", in: app)
        XCTAssertTrue(pathParamRow.waitForExistence(timeout: 5), app.debugDescription)
        let pathRowLabels = collectDescendantLabels(of: pathParamRow)
        XCTAssertTrue(
            pathRowLabels.contains("Path") || pathParamRow.label.contains("Path"),
            "Expected parameter labeled 'Path', got labels=\(pathRowLabels) label='\(pathParamRow.label)'"
        )
        XCTAssertFalse(
            pathRowLabels.contains("Folder"),
            "New View directory parameter must never be labeled 'Folder'."
        )

        // When drilling into Path
        pressKey(.rightArrow, in: app)
        let tileChoice = optionRow("param.choice.directory./projects/project-1/tile-samples", in: app)
        XCTAssertTrue(tileChoice.waitForExistence(timeout: 5), app.debugDescription)
        let pickerLabels = collectDescendantLabels(of: app.descendants(matching: .any)["launcher-options-list"].firstMatch)
        XCTAssertFalse(pickerLabels.contains("Workspace Root (/)"), "Workspace Root (/) must not appear in Path picker.")
        XCTAssertTrue(pickerLabels.filter { $0.hasPrefix("/") }.isEmpty, "Path picker must not render raw slash paths.")
        capture("Omnibar New View Path Picker", in: app)

        // And selecting nested note "Tile samples"
        app.typeText("Tile samples")
        XCTAssertTrue(tileChoice.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Then preview shows untruncated "New View in" verb and leaf-only "Tile samples" pill
        let previewBar = app.descendants(matching: .any)["launcher-command-preview-bar"].firstMatch
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5), app.debugDescription)
        let dirPill = app.descendants(matching: .any)["launcher-preview-value-directory"].firstMatch
        XCTAssertTrue(dirPill.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(dirPill.label.trimmingCharacters(in: .whitespacesAndNewlines), "Tile samples")
        XCTAssertFalse(dirPill.label.contains("/"), "Bound path pill must be leaf-only, got '\(dirPill.label)'")
        XCTAssertFalse(dirPill.label.contains("›"), "Bound path pill must not show breadcrumb chain, got '\(dirPill.label)'")

        let previewLabels = collectDescendantLabels(of: previewBar)
        XCTAssertTrue(
            previewLabels.contains(where: { $0.contains("New View in") || $0.contains("View in") }),
            "Expected untruncated 'View in' verb in preview bar, got: \(previewLabels)"
        )
        capture("Omnibar New View Path Bound", in: app)
        #endif
    }

    // MARK: - Scenario 6: Partial Application, Save as Command, Missing-Param Jump & Left Unwind

    @MainActor
    func testScenario6PartialApplicationSaveCommandPromptAndUnwind() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst partial command save and runtime prompting.")
        #else
        // Given an unlinked workspace where commands are saved as workspace files
        let app = launchSidebarShowcase(unlinkedCommands: true)

        // When configuring Open with Target = Split Right and required Path or URI left unset
        _ = openOmnibar(in: app)
        app.typeText(">Open")
        let openCmdRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Open' OR label BEGINSWITH 'Open,'"))
            .firstMatch
        XCTAssertTrue(openCmdRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        let targetParamRow = optionRow("option.param.disposition", in: app)
        XCTAssertTrue(targetParamRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.downArrow, in: app)
        waitUntil(timeout: 3, message: "Target row must be highlighted.\n\(app.debugDescription)") {
            self.isRowSelected(targetParamRow)
        }
        pressKey(.rightArrow, in: app)

        let splitRightRow = optionRow("param.choice.disposition.split-right", in: app)
        XCTAssertTrue(splitRightRow.waitForExistence(timeout: 5), app.debugDescription)
        app.typeText("Split Right")
        pressKey(.return, in: app)

        // And saving via Save as Command…
        let saveRow = optionRow("option.save-as-command", in: app)
        XCTAssertTrue(saveRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !isRowSelected(saveRow) {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(isRowSelected(saveRow), app.debugDescription)
        pressKey(.return, in: app)

        let savePrompt = app.descendants(matching: .any)["launcher-options-save-title-prompt"].firstMatch
        XCTAssertTrue(savePrompt.waitForExistence(timeout: 5), app.debugDescription)
        app.typeText("Open Split Quick")
        pressKey(.return, in: app)

        let savedRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Open Split Quick'"))
            .firstMatch
        XCTAssertTrue(savedRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Saved Partial Command Before Reopening", in: app)
        dismissOmnibar(in: app)
        app.terminate()
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch.waitForExistence(timeout: 15))

        // When reopening Cmd+P and running the saved partial command
        _ = openOmnibar(in: app)
        app.typeText(">Open Split Quick")
        XCTAssertTrue(savedRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Then it jumps directly into the missing Path or URI picker with zero "Ask on run" row
        let tileChoice = optionRow("param.choice.uri./projects/project-1/tile-samples", in: app)
        XCTAssertTrue(tileChoice.waitForExistence(timeout: 5), "Expected direct jump to Path or URI picker.\n\(app.debugDescription)")
        let promptLabels = collectDescendantLabels(of: app.descendants(matching: .any)["launcher-options-list"].firstMatch)
        XCTAssertFalse(
            promptLabels.contains(where: { $0.localizedCaseInsensitiveContains("Ask on run") }),
            "Missing-parameter prompt must not render an 'Ask on run' row."
        )
        capture("Omnibar Saved Partial Command Prompt", in: app)

        // When pressing Left Arrow
        pressKey(.leftArrow, in: app)

        // Then it unwinds to the full parameter list showing both Path or URI and Target (Split Right)
        let uriParamRow = optionRow("option.param.uri", in: app)
        XCTAssertTrue(uriParamRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(targetParamRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Saved Partial Command Unwound", in: app)

        // When completing Path or URI and executing with Cmd+Return
        pressKey(.rightArrow, in: app)
        app.typeText("Tile samples")
        XCTAssertTrue(tileChoice.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["launcher-preview-value-uri"].firstMatch.waitForExistence(timeout: 5))
        pressKey(.return, modifiers: .command, in: app)

        // Then the Omnibar closes and Tile samples opens in the split pane
        XCTAssertTrue(app.descendants(matching: .any)["launcher-modal"].firstMatch.waitForNonExistence(timeout: 5))
        let tileBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Compare matte vs glossy finish.")).firstMatch
        XCTAssertTrue(tileBody.waitForExistence(timeout: 5), app.debugDescription)
        #endif
    }

    // MARK: - Scenario 7: commands.edit & Multi-Select commands.delete

    @MainActor
    func testScenario7EditUserCommandAndMultiSelectDeleteUserCommand() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst commands.edit and commands.delete flows.")
        #else
        // Given a clean workspace
        let app = launchSidebarShowcase(unlinkedCommands: true)

        func saveQuickCommand(baseQuery: String, savedName: String) {
            _ = openOmnibar(in: app)
            app.typeText(baseQuery)
            pressKey(.rightArrow, in: app)
            let saveRow = optionRow("option.save-as-command", in: app)
            XCTAssertTrue(saveRow.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<8 where !isRowSelected(saveRow) {
                pressKey(.downArrow, in: app)
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertTrue(isRowSelected(saveRow), app.debugDescription)
            pressKey(.return, in: app)
            XCTAssertTrue(app.descendants(matching: .any)["launcher-options-save-title-prompt"].firstMatch.waitForExistence(timeout: 5))
            app.typeText(savedName)
            pressKey(.return, in: app)
            let savedRow = app.descendants(matching: .any)
                .matching(identifier: "launcher-row-cmd:action")
                .containing(NSPredicate(format: "label CONTAINS[c] %@", savedName))
                .firstMatch
            XCTAssertTrue(savedRow.waitForExistence(timeout: 5), app.debugDescription)
            dismissOmnibar(in: app)
        }

        // Save two user commands: "Alpha Cmd" and "Beta Cmd"
        saveQuickCommand(baseQuery: ">Open", savedName: "Alpha Cmd")
        saveQuickCommand(baseQuery: ">New View", savedName: "Beta Cmd")

        // When running Edit User Command to rename Alpha Cmd -> Gamma Cmd with emoji 🚀
        _ = openOmnibar(in: app)
        app.typeText(">Edit User Command")
        let editRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Edit User Command'"))
            .firstMatch
        XCTAssertTrue(editRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Pick Alpha Cmd
        app.typeText("Alpha Cmd")
        let alphaChoice = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-option-row-param.choice.command.'"))
            .firstMatch
        XCTAssertTrue(alphaChoice.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Edit User Command re-opens into parameter list; navigate to Name and set "Gamma Cmd"
        let nameParamRow = optionRow("option.param.name", in: app)
        let iconParamRow = optionRow("option.param.icon", in: app)
        XCTAssertTrue(nameParamRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(iconParamRow.waitForExistence(timeout: 5), app.debugDescription)

        for _ in 0..<4 where !isRowSelected(nameParamRow) {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(isRowSelected(nameParamRow), "Name parameter row must be selected.\n\(app.debugDescription)")
        pressKey(.return, in: app)
        let textEditor = app.descendants(matching: .any)["launcher-composition-text-input"].firstMatch
        XCTAssertTrue(textEditor.waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        pressKey(.delete, in: app)
        app.typeText("Gamma Cmd")
        pressKey(.return, in: app)

        // Move to Icon and set "🚀"
        XCTAssertTrue(iconParamRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !isRowSelected(iconParamRow) {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(isRowSelected(iconParamRow), app.debugDescription)
        pressKey(.return, in: app)
        XCTAssertTrue(textEditor.waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        pressKey(.delete, in: app)
        pasteString("🚀", into: app)
        pressKey(.return, in: app)

        // Commit Edit User Command with Cmd+Return
        XCTAssertTrue(app.descendants(matching: .any)["launcher-command-preview-bar"].firstMatch.waitForExistence(timeout: 5))
        pressKey(.return, modifiers: .command, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["launcher-modal"].firstMatch.waitForNonExistence(timeout: 5))

        // Reopen the same workspace and confirm the edited command persisted.
        app.terminate()
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        XCTAssertTrue(app.descendants(matching: .any)["sidebar-note-projects.md"].firstMatch.waitForExistence(timeout: 15))
        _ = openOmnibar(in: app)
        app.typeText(">Gamma Cmd")
        let gammaRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Gamma Cmd'"))
            .firstMatch
        XCTAssertTrue(gammaRow.waitForExistence(timeout: 5), app.debugDescription)
        capture("Omnibar Edited Command With Emoji", in: app)
        dismissOmnibar(in: app)

        // When running Delete User Command and toggling both Gamma Cmd and Beta Cmd with Space
        _ = openOmnibar(in: app)
        app.typeText(">Delete User Command")
        let deleteRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Delete User Command'"))
            .firstMatch
        XCTAssertTrue(deleteRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        let deleteChoices = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'launcher-option-row-param.choice.command.'"))
        XCTAssertTrue(deleteChoices.element(boundBy: 0).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(deleteChoices.element(boundBy: 1).waitForExistence(timeout: 5), app.debugDescription)

        // Toggle first command with Space, move down, toggle second command with Space
        pressKey(.space, in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        pressKey(.downArrow, in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        pressKey(.space, in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        capture("Omnibar Delete Command Multi Select", in: app)

        // Commit deletion with Return
        pressKey(.return, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["launcher-modal"].firstMatch.waitForNonExistence(timeout: 5))

        // Then both Gamma Cmd and Beta Cmd are gone
        _ = openOmnibar(in: app)
        app.typeText(">Gamma Cmd")
        XCTAssertFalse(gammaRow.waitForExistence(timeout: 1.5), "Deleted Gamma Cmd must no longer exist.")
        dismissOmnibar(in: app)

        _ = openOmnibar(in: app)
        app.typeText(">Beta Cmd")
        let betaRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Beta Cmd'"))
            .firstMatch
        XCTAssertFalse(betaRow.waitForExistence(timeout: 1.5), "Deleted Beta Cmd must no longer exist.")
        #endif
    }

    // MARK: - Scenario 8: New-Window layout.switch & Multi-Window Cmd+P Focus

    @MainActor
    func testScenario8LayoutSwitchNewWindowAndMultiWindowOmnibarFocus() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst multi-window layout.switch.")
        #else
        // Given a workspace with 1 scene window showing the Default layout
        let app = launchSidebarShowcase()
        let sceneWindows = app.windows.matching(identifier: "SceneWindow")
        let initialWindowCount = sceneWindows.count
        XCTAssertEqual(initialWindowCount, 1, "Expected 1 SceneWindow at launch.\n\(app.debugDescription)")

        // When running Layout: Switch to -> Layout: Default -> Target: New Window
        _ = openOmnibar(in: app)
        app.typeText(">Layout: Switch to")
        let switchRow = app.descendants(matching: .any)
            .matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Layout: Switch to' OR label BEGINSWITH 'Layout: Switch to,'"))
            .firstMatch
        XCTAssertTrue(switchRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)

        // Pick Default layout (already active in window 1 -> proves zero 1-window-per-layout block)
        let layoutParamRow = optionRow("option.param.layout", in: app)
        XCTAssertTrue(layoutParamRow.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)
        let defaultLayoutChoice = optionRow("param.choice.layout.default", in: app)
        XCTAssertTrue(defaultLayoutChoice.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)

        // Pick Target: New Window
        let targetParamRow = optionRow("option.param.disposition", in: app)
        XCTAssertTrue(targetParamRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<4 where !isRowSelected(targetParamRow) {
            pressKey(.downArrow, in: app)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(isRowSelected(targetParamRow), app.debugDescription)
        pressKey(.rightArrow, in: app)
        let newWindowChoice = optionRow("param.choice.disposition.new-window", in: app)
        XCTAssertTrue(newWindowChoice.waitForExistence(timeout: 5), app.debugDescription)
        app.typeText("New Window")
        pressKey(.return, in: app)

        // Execute with Cmd+Return
        pressKey(.return, modifiers: .command, in: app)

        // Then a second workspace window opens cleanly (zero 1-window-per-layout block)
        waitUntil(timeout: 8, message: "Expected a second SceneWindow to open for Default layout.\n\(app.debugDescription)") {
            sceneWindows.count >= initialWindowCount + 1
        }
        XCTAssertGreaterThanOrEqual(sceneWindows.count, 2)

        // And pressing Cmd+P opens the Omnibar inside the focused window
        let newWindowInput = openOmnibar(in: app)
        XCTAssertTrue(newWindowInput.exists)
        let windowsWithOmnibar = (0..<sceneWindows.count).filter { idx in
            sceneWindows.element(boundBy: idx).descendants(matching: .any)["launcher-modal"].exists
        }
        XCTAssertEqual(windowsWithOmnibar.count, 1, "Cmd+P must open the Omnibar in exactly one focused window.")
        capture("Omnibar Layout Switch New Window", in: app)
        #endif
    }

    @MainActor
    func testScenario9SavedLayoutPinOpensWorkspacePickerAfterReopening() throws {
        #if !(os(macOS) || targetEnvironment(macCatalyst))
        throw XCTSkip("Exercises Mac Catalyst path pinning and workspace layout selection.")
        #else
        let app = launchSidebarShowcase(unlinkedCommands: true)
        let elements = app.descendants(matching: .any)
        _ = openOmnibar(in: app)
        app.typeText(">Layout: Switch to")
        pressKey(.rightArrow, in: app)

        let saveRow = optionRow("option.save-as-command", in: app)
        XCTAssertTrue(saveRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<5 where !isRowSelected(saveRow) {
            pressKey(.downArrow, in: app)
        }
        XCTAssertTrue(isRowSelected(saveRow), app.debugDescription)
        pressKey(.return, in: app)
        XCTAssertTrue(elements["launcher-options-save-title-prompt"].firstMatch.waitForExistence(timeout: 5))
        app.typeText("Focus Layout")
        pressKey(.return, in: app)
        let saved = elements.matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Focus Layout'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        dismissOmnibar(in: app)

        let projects = elements["sidebar-note-projects.md"].firstMatch
        activateElement(projects)
        _ = openOmnibar(in: app)
        app.typeText(">Page Settings")
        let pageSettings = elements.matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Page Settings' OR label BEGINSWITH 'Page Settings,'")).firstMatch
        XCTAssertTrue(pageSettings.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)
        let pinSettings = elements["path-settings-pinned-commands-row"].firstMatch
        XCTAssertTrue(pinSettings.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(pinSettings)
        let addPin = elements["path-pinned-commands-add-button"].firstMatch
        XCTAssertTrue(addPin.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(addPin)
        let focusCommand = app.buttons.matching(NSPredicate(format: "label == %@", "Focus Layout")).firstMatch
        XCTAssertTrue(focusCommand.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(focusCommand)
        let pinActions = elements.matching(NSPredicate(format: "identifier BEGINSWITH 'path-pin-actions-/.commands/'")).firstMatch
        XCTAssertTrue(pinActions.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(addPin)
        let newView = app.buttons.matching(NSPredicate(format: "label == %@", "New View")).firstMatch
        XCTAssertTrue(newView.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(newView)
        let newViewPinActions = elements["path-pin-actions-workspace.new-view"].firstMatch
        XCTAssertTrue(newViewPinActions.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(pinActions.frame.midY, newViewPinActions.frame.midY, app.debugDescription)
        capture("Pinned Commands Before Reorder", in: app, pinSettings: true)

        activateElement(newViewPinActions)
        let moveUp = elements["Move Up"].firstMatch
        XCTAssertTrue(moveUp.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(moveUp)
        waitUntil(message: "Expected New View above Focus Layout.\n\(app.debugDescription)") {
            newViewPinActions.frame.midY < pinActions.frame.midY
        }
        capture("Pinned Commands After Reorder", in: app, pinSettings: true)
        let closeSettings = elements["path-settings-close"].firstMatch
        XCTAssertTrue(closeSettings.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(closeSettings)

        app.terminate()
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        let reopenedScene = app.windows.matching(identifier: "SceneWindow").firstMatch
        XCTAssertTrue(reopenedScene.waitForExistence(timeout: 15), app.debugDescription)
        activateElement(elements["sidebar-group-switcher"].firstMatch)
        XCTAssertTrue(projects.waitForExistence(timeout: 5), app.debugDescription)
        _ = openOmnibar(in: app)
        app.typeText("Tile samples")
        let descendant = elements.matching(identifier: "launcher-row-note")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Tile samples'")).firstMatch
        XCTAssertTrue(descendant.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.rightArrow, in: app)
        XCTAssertTrue(elements["launcher-scope-breadcrumbs"].firstMatch.waitForExistence(timeout: 5))
        let inheritedPin = elements.matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label CONTAINS[c] 'Focus Layout'")).firstMatch
        XCTAssertTrue(inheritedPin.waitForExistence(timeout: 5), app.debugDescription)
        let inheritedNewViewPin = elements.matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'New View' OR label BEGINSWITH 'New View,'")).firstMatch
        XCTAssertTrue(inheritedNewViewPin.exists, app.debugDescription)
        XCTAssertLessThan(inheritedNewViewPin.frame.midY, inheritedPin.frame.midY, app.debugDescription)
        capture("Saved Focus Layout Pin on Descendant", in: app)

        app.typeText("Focus Layout")
        let windows = app.windows.matching(identifier: "SceneWindow")
        let windowCount = windows.count
        pressKey(.return, in: app)
        let focus = optionRow("param.choice.layout.focus", in: app)
        let defaultLayout = optionRow("param.choice.layout.default", in: app)
        XCTAssertTrue(focus.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(defaultLayout.exists, app.debugDescription)
        XCTAssertEqual(windows.count, windowCount)
        capture("Inherited Focus Layout Picker", in: app)
        app.typeText("Focus")
        pressKey(.return, in: app)
        let launcher = elements["launcher-modal"].firstMatch
        let projectOne = elements["sidebar-note-projects/project-1.md"].firstMatch
        waitUntil(timeout: 8, message: "Expected Focus to scope the current window to Projects.\n\(app.debugDescription)") {
            !launcher.exists && !projects.exists && projectOne.exists
        }
        XCTAssertEqual(windows.count, windowCount)
        capture("Focus Layout After Inherited Pin", in: app)
        #endif
    }

    @MainActor
    func testScenario10DeletedPinRequiresExplicitReplacement() throws {
        #if !os(macOS)
        throw XCTSkip("Exercises the Mac Path Settings command picker.")
        #else
        let app = launchSidebarShowcase(unlinkedCommands: true, deletedCommandPin: true)
        let elements = app.descendants(matching: .any)
        activateElement(elements["sidebar-note-projects.md"].firstMatch)
        _ = openOmnibar(in: app)
        app.typeText(">Page Settings")
        let pageSettings = elements.matching(identifier: "launcher-row-cmd:action")
            .containing(NSPredicate(format: "label == 'Page Settings' OR label BEGINSWITH 'Page Settings,'")).firstMatch
        XCTAssertTrue(pageSettings.waitForExistence(timeout: 5), app.debugDescription)
        pressKey(.return, in: app)
        let pinSettings = elements["path-settings-pinned-commands-row"].firstMatch
        XCTAssertTrue(pinSettings.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(pinSettings)

        let pinActions = elements.matching(NSPredicate(format: "identifier BEGINSWITH 'path-pin-actions-/.commands/'"))
        let unavailable = elements["Unavailable Saved Command"].firstMatch
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pinActions.firstMatch.exists, app.debugDescription)
        let originalPin = pinActions.firstMatch.identifier
        capture("Unavailable Saved Command Before Replacement", in: app, pinSettings: true)
        activateElement(pinActions.firstMatch)
        let chooseReplacement = elements["Choose Replacement"].firstMatch
        XCTAssertTrue(chooseReplacement.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(chooseReplacement)
        let replacement = app.buttons.matching(NSPredicate(format: "label == %@", "Focus Layout")).firstMatch
        XCTAssertTrue(replacement.waitForExistence(timeout: 5), app.debugDescription)
        activateElement(replacement)

        XCTAssertTrue(unavailable.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pinActions.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertNotEqual(pinActions.firstMatch.identifier, originalPin)
        XCTAssertEqual(pinActions.count, 1)
        capture("Saved Command Pin After Replacement", in: app, pinSettings: true)
        #endif
    }

}
