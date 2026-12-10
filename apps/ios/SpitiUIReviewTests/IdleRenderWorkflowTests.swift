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

        let home = app.tabBars.buttons["Home"]
        let homeSettings = app.buttons["home-settings-button"]
        let link = app.links["Linked note"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 20), app.debugDescription)
        let homeWindow = try await recordIdleWindow("home") {
            home.isSelected && homeSettings.isHittable
        }

        let contacts = app.tabBars.buttons["Contacts"]
        contacts.tap()
        let contact = app.buttons["contact-row-contacts/maria-garcia.md"]
        XCTAssertTrue(contact.waitForExistence(timeout: 5), app.debugDescription)
        let contactsWindow = try await recordIdleWindow("contacts") {
            contacts.isSelected && contact.isHittable
        }

        home.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        link.tap()
        let editor = app.textViews["Note text"]
        let noteActions = app.buttons["note-actions"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        let noteWindow = try await recordIdleWindow("note") {
            noteActions.isHittable && (editor.value as? String)?.contains("Opens directly from README") == true
        }

        noteActions.tap()
        let pin = app.buttons["Pin"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5), app.debugDescription)
        let menuWindow = try await recordIdleWindow("note-actions") {
            pin.isHittable
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.82)).tap()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 5), app.debugDescription)
        let peerEdit = app.textViews.matching(
            NSPredicate(format: "label == %@ AND value CONTAINS %@", "Note text", "The peer updated this note.")
        ).firstMatch
        XCTAssertFalse(peerEdit.exists)
        let controlStart = Date().timeIntervalSince1970
        try Data().write(to: fixture.appendingPathComponent("edit"), options: .atomic)
        XCTAssertTrue(peerEdit.waitForExistence(timeout: 20), app.debugDescription)
        let control = TraceWindow(name: "control", start: controlStart, end: Date().timeIntervalSince1970)

        let windows = [homeWindow, contactsWindow, noteWindow, menuWindow, control]
        let attachment = XCTAttachment(data: try JSONEncoder().encode(windows), uniformTypeIdentifier: "public.json")
        attachment.name = "idle-render-windows.json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func recordIdleWindow(_ name: String, isVisible: () -> Bool) async throws -> TraceWindow {
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(isVisible(), "\(name) is visible before recording")
        let start = Date().timeIntervalSince1970
        try await Task.sleep(for: .seconds(8))
        let end = Date().timeIntervalSince1970
        XCTAssertTrue(isVisible(), "\(name) is still visible after recording")
        return TraceWindow(name: name, start: start, end: end)
    }
}
