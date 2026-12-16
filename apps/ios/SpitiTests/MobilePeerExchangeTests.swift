import Foundation
import NotesPeer
import XCTest
@testable import Spiti

final class MobilePeerExchangeTests: XCTestCase {
    @MainActor
    func testAndroidAndIPhoneExchangeNoteSettingsAndAsset() async throws {
        guard let coordinationPath = ProcessInfo.processInfo.environment["SPITI_MOBILE_EXCHANGE_DIR"] else {
            throw XCTSkip("Run this test through scripts/verify-cross-platform-sync.sh --exchange-only.")
        }
        let coordination = URL(fileURLWithPath: coordinationPath, isDirectory: true)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = try WorkspaceStore(rootDirectory: workspace)
        let notes = store.notes

        let notePath = "Exchange/README.md"
        let assetPath = "assets/20261216-c0ffee01.jpg"
        let original = "# iPhone fixture\n\n- [ ] Café and 🍋\n"
        let edited = "# iPhone fixture\n\n- [x] Café and 🍋\n\nAndroid kept the Markdown.\n"
        let androidAsset = Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9])
        let androidSettings = try XCTUnwrap(
            SettingsNode.fromJSON("{\"appearance\":{\"font_size\":\"xl\"},\"exchange\":\"android\"}")
        )

        try notes.createGroup(name: "Synthetic mobile exchange", displayName: "iPhone", localFixture: false)
        try notes.saveNote(path: notePath, markdown: original)
        try notes.saveAsset(path: assetPath, bytes: Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]))
        try notes.setPathSettings(path: "/", settingsJson: "{\"appearance\":{\"font_size\":\"s\"},\"exchange\":\"iphone\"}")

        do {
            try await notes.startSync()
            let invite = try notes.issueInvite(name: "Android")
            let group = try XCTUnwrap(try notes.groupId())
            try "\(group)\n\(invite)\n".write(
                to: coordination.appendingPathComponent("invite"),
                atomically: true,
                encoding: .utf8
            )

            try await waitFor("Android's Markdown, settings and asset") {
                try notes.notes().first { $0.path == notePath }?.markdown == edited
                    && notes.pathSettings()["/"].flatMap(SettingsNode.fromJSON) == androidSettings
                    && notes.readAsset(path: assetPath) == androidAsset
            }
            try notes.saveNote(path: "Exchange/Verified.md", markdown: "# iPhone verified the Android changes\n")
            notes.nudgeSync()

            try await waitFor("Android's receipt of the iPhone acknowledgment") {
                FileManager.default.fileExists(atPath: coordination.appendingPathComponent("android-passed").path)
            }
            await notes.pause()
        } catch {
            await notes.pause()
            throw error
        }
    }

    private func waitFor(_ phase: String, condition: () throws -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(90))
        while try !condition() {
            if clock.now >= deadline {
                throw NSError(domain: "MobilePeerExchange", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Timed out waiting for \(phase)"
                ])
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
