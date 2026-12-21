import Foundation
import UIKit
import XCTest

final class IdleRenderWorkflowTests: XCTestCase {
    private struct TraceWindow: Encodable {
        let name: String
        let start: TimeInterval
        let end: TimeInterval
    }

    @MainActor
    func testRecordIdleWindows() async throws {
        continueAfterFailure = false
        guard let fixturePath = ProcessInfo.processInfo.environment["SPITI_IDLE_RENDER_FIXTURE"] else {
            throw XCTSkip("No isolated idle render peer fixture configured")
        }
        let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
        let inviteText = try String(contentsOf: fixture.appendingPathComponent("invite"), encoding: .utf8)
        let invite = try XCTUnwrap(URL(string: inviteText))
        let app = XCUIApplication()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "The traced app must already be running")
        let onboardingJoin = app.buttons["onboarding-join-group"]
        XCTAssertTrue(onboardingJoin.waitForExistence(timeout: 10), app.debugDescription)
        onboardingJoin.tap()
        let paste = app.buttons["Paste invite link"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription)
        UIPasteboard.general.url = invite
        paste.tap()

        let sidebarButton = app.buttons["scope-title-button"]
        // The synthetic README has one inline link. UIKit can expose it without a label.
        let link = app.scrollViews.firstMatch.links.firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 20), app.debugDescription)
        let homeWindow = try await recordIdleWindow("home", in: app) {
            sidebarButton.isHittable && app.navigationBars["Household Home"].exists && link.isHittable
        }

        sidebarButton.tap()
        let contacts = app.cells["sidebar-view-default-contacts"]
        XCTAssertTrue(contacts.waitForExistence(timeout: 5), app.debugDescription)
        contacts.tap()
        let contact = app.buttons["contact-row-contacts/maria-garcia.md"]
        XCTAssertTrue(contact.waitForExistence(timeout: 5), app.debugDescription)
        let contactsTitle = app.textFields["view-title-field"]
        let contactsWindow = try await recordIdleWindow("contacts", in: app) {
            contactsTitle.value as? String == "Contacts" && contact.isHittable
        }

        sidebarButton.tap()
        let home = app.cells["sidebar-home"]
        XCTAssertTrue(home.waitForExistence(timeout: 5), app.debugDescription)
        home.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        link.tap()
        let originalText = noteText("Opens directly from README.", in: app)
        XCTAssertTrue(originalText.waitForExistence(timeout: 5), app.debugDescription)
        let noteWindow = try await recordIdleWindow("note", in: app) {
            sidebarButton.isHittable && originalText.exists && !app.buttons["note-actions"].exists
        }

        sidebarButton.tap()
        let pageSettings = app.buttons["sidebar-page-settings-button"]
        XCTAssertTrue(pageSettings.waitForExistence(timeout: 5), app.debugDescription)
        pageSettings.tap()
        let settingsClose = app.buttons["path-settings-close"].firstMatch
        XCTAssertTrue(settingsClose.waitForExistence(timeout: 5), app.debugDescription)
        let menuWindow = try await recordIdleWindow("page-settings", in: app) {
            settingsClose.isHittable
        }
        settingsClose.tap()
        XCTAssertTrue(settingsClose.waitForNonExistence(timeout: 5), app.debugDescription)
        let peerEdit = noteText("The peer updated this note.", in: app)
        XCTAssertFalse(peerEdit.exists)
        let controlStart = Date().timeIntervalSince1970
        try Data().write(to: fixture.appendingPathComponent("edit"), options: .atomic)
        XCTAssertTrue(peerEdit.waitForExistence(timeout: 20), app.debugDescription)
        let control = TraceWindow(name: "control", start: controlStart, end: Date().timeIntervalSince1970)
        capture("control", in: app)

        let windows = [homeWindow, contactsWindow, noteWindow, menuWindow, control]
        let attachment = XCTAttachment(data: try JSONEncoder().encode(windows), uniformTypeIdentifier: "public.json")
        attachment.name = "idle-render-windows.json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func noteText(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        ).firstMatch
    }

    @MainActor
    private func recordIdleWindow(
        _ name: String, in app: XCUIApplication, isVisible: () -> Bool
    ) async throws -> TraceWindow {
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(isVisible(), "\(name) is visible before recording")
        let start = Date().timeIntervalSince1970
        try await Task.sleep(for: .seconds(8))
        let end = Date().timeIntervalSince1970
        XCTAssertTrue(isVisible(), "\(name) is still visible after recording")
        capture(name, in: app)
        return TraceWindow(name: name, start: start, end: end)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "idle-render-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
