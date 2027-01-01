import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class MultiHouseholdTests: XCTestCase {
    func testGroupRegistryPersistenceSortingAndFallbackSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = GroupRegistryStore(storageDirectory: dir)
        XCTAssertFalse(store.exists)
        XCTAssertTrue(try store.load().groups.isEmpty)

        let alphaLoc = WorkspaceLocation.workspace(UUID())
        let zuluLoc = WorkspaceLocation.workspace(UUID())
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

    func testWorkspacePoolSkipsLegacyRootEntryInGroupsJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let healthyLocationID = UUID()
        let healthyGroupID = UUID()
        let json = """
        {
          "schemaVersion": 1,
          "groups": [
            {
              "groupID": null,
              "lastActiveAt": "2026-01-01T00:00:00Z",
              "location": { "kind": "legacyRoot" },
              "memberCount": 0,
              "name": "Legacy Local"
            },
            {
              "groupID": "\(healthyGroupID.uuidString)",
              "lastActiveAt": "2026-01-02T00:00:00Z",
              "location": { "kind": "workspace", "id": "\(healthyLocationID.uuidString)" },
              "memberCount": 2,
              "name": "Household"
            }
          ]
        }
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("groups.json"))

        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        XCTAssertEqual(pool.groupRegistry.groups.count, 1)
        let entry = try XCTUnwrap(pool.groupRegistry.entry(forLocation: .workspace(healthyLocationID)))
        XCTAssertEqual(entry.groupID, healthyGroupID)
        XCTAssertEqual(entry.name, "Household")
        XCTAssertEqual(entry.memberCount, 2)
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

        let tmpA = dirA.appendingPathComponent("shared-a.jpg")
        let tmpB = dirB.appendingPathComponent("shared-b.jpg")
        try dataA.write(to: tmpA)
        try dataB.write(to: tmpB)
        _ = try storeA.importAsset(fromFileURL: tmpA, atAssetPath: "shared.jpg")
        _ = try storeB.importAsset(fromFileURL: tmpB, atAssetPath: "shared.jpg")

        let imageA = try XCTUnwrap(storeA.image(for: "shared.jpg"))
        let imageB = try XCTUnwrap(storeB.image(for: "shared.jpg"))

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

    func testWorkspacePoolKeepsGroupsWarmForInstantSwitchingAndMultiWindow() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        let windowA = UUID()
        let windowB = UUID()

        let sessionA = try await pool.createGroup(name: "Personal", displayName: "Alex", in: windowA)
        sessionA.store.edit("home.md", text: "# Personal\n- [ ] Task A\n")
        pool.registerWindow(windowA, location: sessionA.location, isActive: true)

        let sessionB = try await pool.createGroup(name: "Household", displayName: "Alex", in: windowB)
        sessionB.store.edit("home.md", text: "# Household\n- [ ] Task B\n")
        pool.registerWindow(windowB, location: sessionB.location, isActive: true)

        XCTAssertEqual(pool.loadedLocations, Set([sessionA.location, sessionB.location]))
        XCTAssertTrue(pool.cachedSession(for: sessionA.location) === sessionA)
        XCTAssertTrue(pool.cachedSession(for: sessionB.location) === sessionB)

        let entryA = try XCTUnwrap(pool.groupRegistry.entry(forLocation: sessionA.location))
        let entryB = try XCTUnwrap(pool.groupRegistry.entry(forLocation: sessionB.location))

        // Switch windowA from Personal -> Household and back to Personal: must reuse the exact
        // warm sessions without tearing down or reopening SQLite.
        let start = ContinuousClock().now
        let switchedToB = try await pool.switchGroup(to: entryB, in: windowA)
        let switchedBackToA = try await pool.switchGroup(to: entryA, in: windowA)
        let elapsed = ContinuousClock().now - start

        XCTAssertTrue(switchedToB === sessionB)
        XCTAssertTrue(switchedBackToA === sessionA)
        XCTAssertEqual(pool.loadedLocations, Set([sessionA.location, sessionB.location]))
        XCTAssertLessThan(elapsed, .milliseconds(250))

        // Window active tracking across multiple windows.
        pool.setWindowActive(windowA, isActive: false)
        XCTAssertTrue(pool.hasActiveWindow)
        pool.setWindowActive(windowB, isActive: false)
        XCTAssertFalse(pool.hasActiveWindow)
        pool.setWindowActive(windowA, isActive: true)
        XCTAssertTrue(pool.hasActiveWindow)

        // Memory pressure evicts only sessions not currently displayed in any open window (on iOS;
        // on Mac Catalyst joined sessions stay warm so the embedded control host keeps serving CLI callers).
        pool.unregisterWindow(windowB)
        pool.evictUnusedSessions()
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(pool.loadedLocations, Set([sessionA.location, sessionB.location]))
        #else
        XCTAssertEqual(pool.loadedLocations, Set([sessionA.location]))
        #endif
    }

    func testWorkspaceStoreOpenAsyncAndPrewarmDerivedCaches() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let initial = try await WorkspaceStore.openAsync(rootDirectory: dir, cacheNamespace: "async-test")
        initial.edit("home.md", text: "# Home\nHello #world\n")
        initial.edit("projects/plan.md", text: "# Plan\nDetails\n")

        let reopened = try await WorkspaceStore.openAsync(rootDirectory: dir, cacheNamespace: "async-test")
        reopened.prewarmDerivedCaches()

        XCTAssertEqual(reopened.paths.count, 2)
        XCTAssertTrue(reopened.index.allTags.contains(where: { $0.tag == "world" }))
        XCTAssertFalse(reopened.sidebarTree.isEmpty)
    }

    func testWorkspaceLoadFailurePreservesErrorAndHidesChooseFolderForAppStorage() {
        struct SampleStorageError: LocalizedError {
            var errorDescription: String? { "Could not open notes storage" }
        }

        let appStorageFailure = WorkspaceLoadFailure(
            error: SampleStorageError(),
            hasFolder: false,
            isMac: true
        )
        XCTAssertEqual(appStorageFailure.title, "Notes unavailable")
        XCTAssertEqual(appStorageFailure.message, "Could not open notes storage")
        XCTAssertFalse(appStorageFailure.showsChooseFolder)
        XCTAssertFalse(appStorageFailure.showsUseAppStorage)

        let folderFailureMac = WorkspaceLoadFailure(
            error: NotesFolderError.unavailable,
            hasFolder: true,
            isMac: true
        )
        XCTAssertEqual(folderFailureMac.title, "Notes folder unavailable")
        XCTAssertEqual(folderFailureMac.message, NotesFolderError.unavailable.errorDescription)
        XCTAssertTrue(folderFailureMac.showsChooseFolder)
        XCTAssertTrue(folderFailureMac.showsUseAppStorage)

        let folderFailureIOS = WorkspaceLoadFailure(
            error: NotesFolderError.unavailable,
            hasFolder: true,
            isMac: false
        )
        XCTAssertFalse(folderFailureIOS.showsChooseFolder)
        XCTAssertTrue(folderFailureIOS.showsUseAppStorage)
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
