import NotesPeer
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class MultiHouseholdTests: XCTestCase {
    func testGroupRegistryPersistenceSortingAndFallbackSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = GroupRegistryStore(storageDirectory: dir)
        XCTAssertFalse(store.exists)
        XCTAssertTrue(try store.load().groups.isEmpty)

        let alphaLoc = WorkspaceLocation.workspace(UUID())
        let zuluLoc = WorkspaceLocation.legacyRoot
        let cabinLoc = WorkspaceLocation.workspace(UUID())
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        var registry = GroupRegistry()
        registry.upsert(
            location: zuluLoc,
            groupID: UUID(),
            name: "Zulu House",
            memberCount: 3,
            activatedAt: now.addingTimeInterval(-600)
        )
        registry.upsert(
            location: alphaLoc,
            groupID: UUID(),
            name: "Alpha Home",
            memberCount: 2,
            activatedAt: now
        )
        registry.upsert(
            location: cabinLoc,
            groupID: UUID(),
            name: "Island Cabin",
            memberCount: 1,
            activatedAt: now.addingTimeInterval(-120)
        )

        try store.save(registry)
        XCTAssertTrue(store.exists)

        let reloaded = try store.load()
        XCTAssertEqual(reloaded.schemaVersion, GroupRegistry.currentSchemaVersion)
        XCTAssertEqual(reloaded.sortedGroups.map(\.name), ["Alpha Home", "Island Cabin", "Zulu House"])

        // Fallback excludes the unlinked entry and picks the most recently active remaining group.
        XCTAssertEqual(reloaded.fallbackEntry(excluding: alphaLoc)?.location, cabinLoc)
        XCTAssertEqual(reloaded.fallbackEntry(excluding: cabinLoc)?.location, alphaLoc)

        var reduced = reloaded
        reduced.remove(location: alphaLoc)
        XCTAssertEqual(reduced.fallbackEntry(excluding: cabinLoc)?.location, zuluLoc)
        reduced.remove(location: cabinLoc)
        XCTAssertNil(reduced.fallbackEntry(excluding: zuluLoc))
    }

    func testGroupRegistryUpsertDeduplicatesByGroupIDAndUpdatesMetadata() {
        var registry = GroupRegistry()
        let groupID = UUID()
        let location = WorkspaceLocation.workspace(UUID())
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        XCTAssertTrue(registry.upsert(location: location, groupID: groupID, name: "Household", memberCount: 1, activatedAt: t0))
        XCTAssertFalse(registry.upsert(location: location, groupID: groupID, name: "Household", memberCount: 1))
        XCTAssertTrue(registry.upsert(location: location, groupID: groupID, name: "Athens Home", memberCount: 2))

        XCTAssertEqual(registry.groups.count, 1)
        XCTAssertEqual(registry.entry(forGroupID: groupID)?.name, "Athens Home")
        XCTAssertEqual(registry.entry(forGroupID: groupID)?.memberCount, 2)
        XCTAssertEqual(registry.entry(forGroupID: groupID)?.lastActiveAt, t0)
    }

    func testWorkspaceMediaIsolatesIdenticalAssetPathsAcrossWorkspaces() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            WorkspaceMedia.clearAllCache()
        }

        WorkspaceMedia.clearAllCache()
        let storeA = try WorkspaceStore(rootDirectory: dirA, cacheNamespace: "group-A")
        let storeB = try WorkspaceStore(rootDirectory: dirB, cacheNamespace: "group-B")

        let dataA = try XCTUnwrap(makeSolidJPEG(color: .systemRed, size: CGSize(width: 40, height: 20)))
        let dataB = try XCTUnwrap(makeSolidJPEG(color: .systemBlue, size: CGSize(width: 24, height: 48)))

        try storeA.saveAsset(path: "assets/shared.jpg", data: dataA)
        try storeB.saveAsset(path: "assets/shared.jpg", data: dataB)

        let imageA = try XCTUnwrap(storeA.image(for: "assets/shared.jpg"))
        let imageB = try XCTUnwrap(storeB.image(for: "assets/shared.jpg"))

        XCTAssertEqual(Int(imageA.size.width), 40)
        XCTAssertEqual(Int(imageA.size.height), 20)
        XCTAssertEqual(Int(imageB.size.width), 24)
        XCTAssertEqual(Int(imageB.size.height), 48)
    }

    func testInspectInviteExtractsGroupIDAndName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Beach House", displayName: "Alex")

        let expectedID = try XCTUnwrap(store.groupID)
        let link = try sync.issueInvite(name: "Casey")
        let invite = try XCTUnwrap(NotesInvite(url: link))
        let info = try XCTUnwrap(inspectInvite(token: invite.token))

        XCTAssertEqual(UUID(uuidString: info.groupId), expectedID)
        XCTAssertEqual(info.groupName, "Beach House")
        XCTAssertNil(inspectInvite(token: "invalid-token"))
    }

    private func makeSolidJPEG(color: UIColor, size: CGSize) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return image.jpegData(compressionQuality: 0.9)
    }
}
