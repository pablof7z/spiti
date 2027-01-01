import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class MultiDeviceIdentityTests: XCTestCase {
    func testDeviceIdentityStorePersistsStableDeviceID() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-device-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DeviceIdentityStore(storageDirectory: dir)
        let first = store.loadOrCreate()
        let second = store.loadOrCreate()

        XCTAssertEqual(first.deviceID, second.deviceID)
        XCTAssertFalse(first.deviceName.isEmpty)
        XCTAssertTrue(["iphone", "ipad", "mac"].contains(first.deviceClass))
    }

    func testDevicePairingLinkParsingAndExtraction() throws {
        let link = try DevicePairingLink(token: "abcDEF123_-")
        XCTAssertEqual(link.link.absoluteString, "https://notes.f7z.io/pair#pair.abcDEF123_-")
        XCTAssertEqual(link.deepLink.absoluteString, "spiti://pair#pair.abcDEF123_-")

        XCTAssertEqual(DevicePairingLink(url: link.link), link)
        XCTAssertEqual(DevicePairingLink(url: link.deepLink), link)
        XCTAssertNil(NotesInvite(url: link.link))

        let extracted = NotesInvite.extract(from: "Pair here: \(link.link.absoluteString).")
        XCTAssertEqual(extracted, link.link)
    }

    func testDeviceAggregationDeduplicatesAcrossGroupsAndMarksCurrentDevice() {
        let myDeviceID = UUID()
        let laptopID = UUID()
        let group1 = UUID()
        let group2 = UUID()
        let local = DeviceIdentity(deviceID: myDeviceID, deviceName: "Alice iPhone", deviceClass: "iphone")

        let summaries = DeviceAggregation.aggregate(
            groups: [
                .init(groupID: group1, devices: [
                    PeerDevice(endpoint: "ep-phone-1", deviceId: myDeviceID.uuidString, deviceName: "Alice iPhone", deviceClass: "iphone", isCurrentEndpoint: true),
                    PeerDevice(endpoint: "ep-mac-1", deviceId: laptopID.uuidString, deviceName: "Alice Mac", deviceClass: "mac", isCurrentEndpoint: false),
                ]),
                .init(groupID: group2, devices: [
                    PeerDevice(endpoint: "ep-phone-2", deviceId: myDeviceID.uuidString, deviceName: "Alice iPhone", deviceClass: "iphone", isCurrentEndpoint: true),
                    PeerDevice(endpoint: "ep-mac-2", deviceId: laptopID.uuidString, deviceName: "Alice Mac", deviceClass: "mac", isCurrentEndpoint: false),
                    PeerDevice(endpoint: "ep-legacy-2", deviceId: nil, deviceName: nil, deviceClass: nil, isCurrentEndpoint: false),
                ]),
            ],
            localIdentity: local
        )

        XCTAssertEqual(summaries.count, 3)
        XCTAssertTrue(summaries[0].isCurrentDevice)
        XCTAssertEqual(summaries[0].displayName, "Alice iPhone")
        XCTAssertEqual(summaries[0].groupIDs.count, 2)

        let mac = summaries.first { $0.displayName == "Alice Mac" }
        XCTAssertNotNil(mac)
        XCTAssertFalse(mac!.isCurrentDevice)
        XCTAssertEqual(mac!.groupIDs.count, 2)

        let legacy = summaries.first { $0.displayName == "Linked Device" }
        XCTAssertNotNil(legacy)
        XCTAssertEqual(legacy!.groupIDs, [group2])
    }

    func testPerPersonPresenceHidesSelfDevicesAndDeduplicatesRemoteDevices() {
        let aliceID = UUID()
        let bobID = UUID()
        let roster = HouseholdRoster(
            currentMemberID: aliceID,
            members: [
                HouseholdMember(id: aliceID, name: "Alice", detail: nil, active: true, endpoints: ["alice-phone", "alice-mac"]),
                HouseholdMember(id: bobID, name: "Bob", detail: nil, active: true, endpoints: ["bob-phone", "bob-ipad"]),
            ]
        )

        let raw = [
            PeerPresence(endpoint: "alice-mac", presentity: .member, name: "Alice", editing: true, activity: .editing, selectionStart: 10, selectionEnd: 10),
            PeerPresence(endpoint: "bob-phone", presentity: .member, name: "Bob", editing: false, activity: .viewing, selectionStart: nil, selectionEnd: nil),
            PeerPresence(endpoint: "bob-ipad", presentity: .member, name: "Bob", editing: true, activity: .editing, selectionStart: 5, selectionEnd: 8),
        ]

        let deduplicated = roster.deduplicatedPresence(raw)
        XCTAssertEqual(deduplicated.count, 1)
        XCTAssertEqual(deduplicated[0].name, "Bob")
        XCTAssertTrue(deduplicated[0].editing)
        XCTAssertEqual(deduplicated[0].selectionStart, 5)
        XCTAssertEqual(deduplicated[0].selectionEnd, 8)
    }

    func testExternalPresenceAllowsOwnDaemonBlocksHiddenAndScopesByTransportPeer() {
        let aliceID = UUID()
        let bobID = UUID()
        let hiddenID = UUID()
        let roster = HouseholdRoster(
            currentMemberID: aliceID,
            members: [
                HouseholdMember(id: aliceID, name: "Alice", detail: nil, active: true, endpoints: ["alice-daemon"]),
                HouseholdMember(id: bobID, name: "Bob", detail: nil, active: true, endpoints: ["bob-daemon"]),
                HouseholdMember(id: hiddenID, name: "Kind2", detail: nil, active: true, hidden: true, endpoints: ["hidden-daemon"]),
            ]
        )

        let raw = [
            // Own daemon emitting Member presence is still hidden (self-device).
            PeerPresence(endpoint: "alice-daemon", presentity: .member, name: "Alice", editing: true, activity: .editing, selectionStart: nil, selectionEnd: nil),
            // Own daemon emitting External agent presence IS visible.
            PeerPresence(endpoint: "alice-daemon", presentity: .external(system: "mosaico", id: "gale-agy", name: "gale-agy"), name: "gale-agy", editing: true, activity: .working(status: "Running turn"), selectionStart: nil, selectionEnd: nil),
            // Hidden peer attempting to bypass hiding via External IS still blocked.
            PeerPresence(endpoint: "hidden-daemon", presentity: .external(system: "mosaico", id: "sneaky", name: "sneaky"), name: "sneaky", editing: true, activity: .working(status: nil), selectionStart: nil, selectionEnd: nil),
            // Another peer using the same (system, id) stays distinct (cannot hijack/shadow).
            PeerPresence(endpoint: "bob-daemon", presentity: .external(system: "mosaico", id: "gale-agy", name: "gale-agy"), name: "gale-agy", editing: true, activity: .working(status: nil), selectionStart: nil, selectionEnd: nil),
        ]

        let deduplicated = roster.deduplicatedPresence(raw)
        XCTAssertEqual(deduplicated.count, 2)
        XCTAssertEqual(deduplicated[0].endpoint, "ext:alice-daemon:mosaico:gale-agy")
        XCTAssertEqual(deduplicated[1].endpoint, "ext:bob-daemon:mosaico:gale-agy")
    }
}
