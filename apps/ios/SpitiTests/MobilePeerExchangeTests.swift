import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import NotesPeer
import XCTest
@testable import Spiti
@testable import SpitiCore

final class MobilePeerExchangeTests: XCTestCase {
    private let androidCompanion = "Android companion"
    private let iphoneCompanion = "iPhone companion"
    private let iphoneAvatar = Data([0xFF, 0xD8, 0x11, 0xFF, 0xD9])
    private let androidAvatar = Data([0xFF, 0xD8, 0x12, 0xFF, 0xD9])

    @MainActor
    func testAndroidAndIPhoneExchangeAndPairDevices() async throws {
        guard let coordinationPath = ProcessInfo.processInfo.environment["SPITI_MOBILE_EXCHANGE_DIR"] else {
            throw XCTSkip("Run this test through scripts/verify-cross-platform-sync.sh --exchange-only.")
        }
        let coordination = URL(fileURLWithPath: coordinationPath, isDirectory: true)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = try WorkspaceStore(rootDirectory: workspace)
        let notes = store.notes

        let notePath = "Exchange.md"
        let viewPath = "Exchange/Priorities.md"
        let sortTokens = ["-property:priority", "-updatedAt", "title"]
        let originalView = """
            ---
            type: view
            ---
            # iPhone priorities

            ```spiti-view
            {"viewAs":"notes","sort":{"by":["-property:priority","-updatedAt","title"],"limit":3},"fixtureExtension":{"kept":true}}
            ```

            """
        let assetPath = "assets/20261216-c0ffee01.jpg"
        let original = "# iPhone fixture\n\n- [ ] Café and 🍋\n"
        let edited = "# iPhone fixture\n\n- [x] Café and 🍋\n\nAndroid kept the Markdown.\n"
        let androidAsset = Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9])
        var androidSettings = SettingsNode()
        androidSettings.appearanceFontSize = .extraLarge
        androidSettings.raw["exchange"] = .string("android")

        var iphoneSettings = SettingsNode()
        iphoneSettings.appearanceFontSize = .small
        iphoneSettings.raw["exchange"] = .string("iphone")

        try notes.createGroup(name: "Synthetic mobile exchange", displayName: "iPhone", localFixture: false)
        try notes.saveNote(path: notePath, markdown: original)
        try notes.saveNote(path: viewPath, markdown: originalView)
        try notes.setPropertyType(key: "priority", valueType: "number")
        let iphoneAssetFile = workspace.appendingPathComponent("iphone-asset.jpg")
        try Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]).write(to: iphoneAssetFile)
        _ = try notes.importAssetFromFile(srcFilePath: iphoneAssetFile.path, targetAssetPath: assetPath)
        try PathSettingsBridge.save(path: "/", node: iphoneSettings, to: notes)

        let inactivePath = workspace.appendingPathComponent("iphone-inactive.sqlite").path
        let inactive = try LocalNotes.open(path: inactivePath)
        try inactive.createGroup(name: "iPhone's second group", displayName: "iPhone", localFixture: false)
        let inactiveGroup = try XCTUnwrap(try inactive.groupId())

        do {
            try await notes.startSync()
            let invite = try notes.issueInvite(name: "Android")
            let group = try XCTUnwrap(try notes.groupId())
            let host = try await DevicePairingHost.start(
                activeGroup: notes, inactiveStatePaths: [inactivePath],
                displayName: "iPhone", avatar: iphoneAvatar, localFixture: false
            )
            defer { host.cancel() }
            let hostResult = Task { try await host.waitForPairing() }
            try [group, invite, host.pairingToken(), inactiveGroup, ""].joined(separator: "\n").write(
                to: coordination.appendingPathComponent("invite"),
                atomically: true,
                encoding: .utf8
            )

            try await waitFor("Android's edit of the iPhone's compound-sort View") {
                guard let source = try notes.notes().first(where: { $0.path == viewPath })?.markdown,
                      let view = ViewDocument.parse(path: viewPath, markdown: source),
                      view.title == "Android priorities" else { return false }
                XCTAssertEqual(view.sort.clauses.map(\.wireToken), sortTokens)
                XCTAssertEqual(view.sort.limit, 3)
                XCTAssertEqual(
                    ViewDocument.extractViewBlockJSON(from: source),
                    ViewDocument.extractViewBlockJSON(from: originalView)
                )
                return true
            }
            let renamedSource = try XCTUnwrap(try notes.notes().first { $0.path == viewPath }?.markdown)
            var renamedView = try XCTUnwrap(ViewDocument.parse(path: viewPath, markdown: renamedSource))
            renamedView.showMatchingCount = false
            let changedSource = ViewDocument.serialize(renamedView, existingMarkdown: renamedSource)
            let saved = try notes.saveNoteIfUnchanged(path: viewPath, expectedMarkdown: renamedSource, markdown: changedSource)
            XCTAssertTrue(saved.saved)
            notes.nudgeSync()
            try await waitFor("Android's confirmation of the iPhone's View option edit") {
                try self.hasNote(notes, path: "Exchange/View Verified.md", markdown: "# Android verified the View settings\n")
            }
            print("View round trip passed for both clients.")

            try await waitFor("Android's Markdown, settings and asset") {
                try notes.notes().first { $0.path == notePath }?.markdown == edited
                    && PathSettingsBridge.loadAll(from: notes)["/"] == androidSettings
                    && (try notes.localAssetPath(path: assetPath).flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }) == androidAsset
            }
            try notes.saveNote(path: "Exchange/Verified.md", markdown: "# iPhone verified the Android changes\n")
            notes.nudgeSync()

            try await waitFor("the paired Android device's note") {
                try self.hasNote(notes, path: "Exchange/Android Companion.md", markdown: "# Android companion\n")
            }
            let pairedName = try await exchangeStep("Complete pairing the Android companion to iPhone") {
                try await hostResult.value
            }
            XCTAssertEqual(pairedName, androidCompanion)
            let device = try XCTUnwrap(try notes.linkedDevices().first { $0.deviceName == androidCompanion })
            XCTAssertEqual(device.deviceClass, "android")
            try revoke(device, active: notes, inactivePath: inactivePath)
            try notes.saveNote(path: "Exchange/Android Companion Revoked.md", markdown: "# Android companion revoked\n")
            notes.nudgeSync()

            try await pairWithAndroid(
                coordination: coordination, workspace: workspace, group: group, originalNotes: notes
            )

            try await waitFor("Android's receipt of the iPhone acknowledgment") {
                FileManager.default.fileExists(atPath: coordination.appendingPathComponent("android-passed").path)
            }
            await notes.pause()
        } catch {
            await notes.pause()
            throw error
        }
    }

    private func pairWithAndroid(
        coordination: URL, workspace: URL, group: String, originalNotes: LocalNotes
    ) async throws {
        let offer = coordination.appendingPathComponent("android-pairing")
        try await waitFor("Android's pairing offer") {
            FileManager.default.fileExists(atPath: offer.path)
        }
        let fields = try String(contentsOf: offer, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true)
        guard fields.count == 2 else {
            throw NSError(domain: "MobilePeerExchange", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Android's pairing offer is incomplete"
            ])
        }
        try FileManager.default.removeItem(at: offer)

        let deviceID = UUID().uuidString.lowercased()
        let transfer = try await exchangeStep("Pair the iPhone companion to Android") {
            try await pairWithDevice(
                token: String(fields[0]), deviceId: deviceID, deviceName: iphoneCompanion, deviceClass: "iphone",
                existingGroupIds: [], localFixture: false
            )
        }
        XCTAssertEqual(transfer.displayName, "Android")
        XCTAssertEqual(transfer.avatar, androidAvatar)
        XCTAssertTrue(transfer.skippedGroupIds.isEmpty)
        XCTAssertEqual(Set(transfer.groups.map(\.groupId)), [group, String(fields[1])])
        XCTAssertEqual(transfer.groups.count, 2)

        let active = try XCTUnwrap(transfer.groups.first { $0.isActive })
        let inactive = try XCTUnwrap(transfer.groups.first { !$0.isActive })
        XCTAssertEqual(active.groupId, group)
        XCTAssertEqual(active.groupName, "Synthetic mobile exchange")
        XCTAssertEqual(inactive.groupId, String(fields[1]))
        XCTAssertEqual(inactive.groupName, "Android's second group")
        let inactiveVault = try LocalNotes.open(path: workspace.appendingPathComponent("paired-inactive.sqlite").path)
        try enroll(inactive, in: inactiveVault, deviceID: deviceID)
        let companion = try LocalNotes.open(path: workspace.appendingPathComponent("paired-active.sqlite").path)
        try enroll(active, in: companion, deviceID: deviceID)

        do {
            try await exchangeStep("Start the paired iPhone's workspace sync") {
                try await companion.startSync()
            }
            try await waitFor("the paired iPhone's initial sync") {
                try self.hasNote(companion, path: "Exchange/Verified.md", markdown: "# iPhone verified the Android changes\n")
            }
            try companion.saveNote(path: "Exchange/iPhone Companion.md", markdown: "# iPhone companion\n")
            companion.nudgeSync()

            try await waitFor("Android to revoke the paired iPhone") {
                try self.hasNote(
                    originalNotes, path: "Exchange/iPhone Companion Revoked.md", markdown: "# iPhone companion revoked\n"
                ) && originalNotes.roster()?.members.contains {
                    $0.endpoints.contains(companion.endpointId())
                } == false
            }
            await companion.pause()
            do {
                try await companion.synchronize()
                XCTFail("The revoked iPhone companion could still sync")
            } catch WorkspaceError.ApprovalRequired {
                // The remote peers denied this endpoint after revocation.
            } catch {
                throw exchangeError("Reconnect the revoked iPhone companion", underlying: error)
            }
            try originalNotes.saveNote(path: "Exchange/Revocation Verified.md", markdown: "# iPhone verified revocation\n")
            originalNotes.nudgeSync()
            await companion.pause()
        } catch {
            await companion.pause()
            throw error
        }
    }

    private func enroll(_ group: PairedGroupResult, in notes: LocalNotes, deviceID: String) throws {
        try notes.enrollPaired(
            secretKey: group.secretKey, peopleSnapshot: group.peopleSnapshot, deviceId: deviceID,
            deviceName: iphoneCompanion, deviceClass: "iphone", localFixture: false
        )
        XCTAssertEqual(try notes.groupId(), group.groupId)
        let roster = try XCTUnwrap(try notes.roster())
        XCTAssertEqual(roster.members.first { $0.id == roster.currentMemberId }?.name, "Android")
    }

    private func revoke(_ device: PeerDevice, active: LocalNotes, inactivePath: String) throws {
        let deviceID = try XCTUnwrap(device.deviceId)
        XCTAssertTrue(try linkedDevicesAtStatePath(statePath: inactivePath).contains { $0.deviceId == deviceID })
        XCTAssertTrue(try active.removeDevice(deviceId: deviceID, endpoint: nil))
        XCTAssertTrue(try removeDeviceAtStatePath(statePath: inactivePath, deviceId: deviceID, endpoint: nil))
        XCTAssertFalse(try active.linkedDevices().contains { $0.deviceId == deviceID })
        XCTAssertFalse(try linkedDevicesAtStatePath(statePath: inactivePath).contains { $0.deviceId == deviceID })
    }

    private func hasNote(_ notes: LocalNotes, path: String, markdown: String) throws -> Bool {
        try notes.notes().contains { $0.path == path && $0.markdown == markdown }
    }

    private func exchangeStep<Value>(_ phase: String, _ operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch {
            throw exchangeError(phase, underlying: error)
        }
    }

    private func exchangeError(_ phase: String, underlying: any Error) -> NSError {
        NSError(domain: "MobilePeerExchange", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "\(phase): \(underlying)",
            NSUnderlyingErrorKey: underlying,
        ])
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
