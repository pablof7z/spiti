import XCTest
@testable import Spiti

@MainActor
final class SettingsTests: XCTestCase {
    func testNamesPersistIndependentlyAndMustBeNonblank() throws {
        let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let firstStore = try WorkspaceStore(rootDirectory: first)
        let secondStore = try WorkspaceStore(rootDirectory: second)
        try firstStore.setDisplayName(" Alice ")
        try secondStore.setDisplayName("Bob")
        XCTAssertThrowsError(try firstStore.setDisplayName("  "))
        XCTAssertEqual(try WorkspaceStore(rootDirectory: first).displayName, "Alice")
        XCTAssertEqual(try WorkspaceStore(rootDirectory: second).displayName, "Bob")
    }

    func testUpdatingDisplayNameSyncsLocalStoreAndGroupRoster() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Pablo (iPhone)")

        XCTAssertEqual(store.displayName, "Pablo (iPhone)")
        XCTAssertEqual(store.roster?.currentMember?.name, "Pablo (iPhone)")

        try sync.updateDisplayName("  Pablo  ")
        XCTAssertEqual(store.displayName, "Pablo")
        XCTAssertEqual(store.roster?.currentMember?.name, "Pablo")
        XCTAssertThrowsError(try sync.updateDisplayName("   "))

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.displayName, "Pablo")
        XCTAssertEqual(reloaded.roster?.currentMember?.name, "Pablo")
    }

    func testRenamingGroupPersistsAndPreservesGroupID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: true)
        try sync.createGroup(name: "Household", displayName: "Pablo")

        let originalID = try XCTUnwrap(store.groupID)
        XCTAssertEqual(store.groupName, "Household")

        try sync.renameGroup("  Athens Home  ")
        XCTAssertEqual(store.groupName, "Athens Home")
        XCTAssertEqual(store.groupID, originalID)
        XCTAssertThrowsError(try sync.renameGroup("   "))
        XCTAssertThrowsError(try sync.renameGroup(String(repeating: "a", count: 121)))

        let reloaded = try WorkspaceStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.groupName, "Athens Home")
        XCTAssertEqual(reloaded.groupID, originalID)
    }
}
