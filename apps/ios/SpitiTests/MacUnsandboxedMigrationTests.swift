#if targetEnvironment(macCatalyst)
import XCTest
@testable import Spiti

final class MacUnsandboxedMigrationTests: XCTestCase {
    private var tempRoot: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpitiMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defaultsSuiteName = "SpitiMigrationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: tempRoot)
        super.tearDown()
    }

    private func makePaths() -> MacUnsandboxedMigration.Paths {
        MacUnsandboxedMigration.Paths(
            containerAppSupport: tempRoot.appendingPathComponent("container/Application Support/Spiti", isDirectory: true),
            containerPreferencesPlist: tempRoot.appendingPathComponent("container/Preferences/app.pfer.spiti.plist"),
            daemonGroupsDir: tempRoot.appendingPathComponent("home/.spiti/groups", isDirectory: true),
            destinationAppSupport: tempRoot.appendingPathComponent("dest/Application Support/Spiti", isDirectory: true)
        )
    }

    func testFreshInstallIsNoOp() {
        let paths = makePaths()
        let report = MacUnsandboxedMigration.migrateIfNeeded(paths: paths, preferences: defaults)
        XCTAssertEqual(report.phase, .notNeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.destinationAppSupport.path))
    }

    func testCombinedContainerAndDaemonUpgradePreservesSourcesAndValidatesBookmarks() throws {
        let paths = makePaths()
        let fm = FileManager.default

        // Populate Catalyst container layout with one group + note.
        let containerGroupID = UUID()
        let containerLoc = WorkspaceLocation.workspace(containerGroupID)
        let containerWorkDir = containerLoc.directory(in: paths.containerAppSupport)
        try fm.createDirectory(at: containerWorkDir.appendingPathComponent("notes", isDirectory: true), withIntermediateDirectories: true)
        try "container-sqlite".write(to: containerWorkDir.appendingPathComponent("workspace.sqlite"), atomically: true, encoding: .utf8)
        try "# From Container\n".write(to: containerWorkDir.appendingPathComponent("notes/welcome.md"), atomically: true, encoding: .utf8)
        var containerReg = GroupRegistry()
        containerReg.upsert(location: containerLoc, groupID: containerGroupID, name: "Household", memberCount: 3, activatedAt: Date())
        try GroupRegistryStore(storageDirectory: paths.containerAppSupport).save(containerReg)

        // Populate container preferences with normal key + valid bookmark + stale bookmark.
        try fm.createDirectory(at: paths.containerPreferencesPlist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let validBookmarkData = Data("valid-bookmark".utf8)
        let staleBookmarkData = Data("stale-sandbox-bookmark".utf8)
        let plistDict: NSDictionary = [
            "spiti.theme": "warm",
            "folder-bookmark-good": validBookmarkData,
            "folder-bookmark-stale": staleBookmarkData,
            "NSWindow Frame Main": "should-be-skipped"
        ]
        XCTAssertTrue(plistDict.write(to: paths.containerPreferencesPlist, atomically: true))

        // Populate standalone daemon layout with a second group.
        let daemonGroupID = UUID()
        let daemonGroupDir = paths.daemonGroupsDir.appendingPathComponent(daemonGroupID.uuidString, isDirectory: true)
        try fm.createDirectory(at: daemonGroupDir.appendingPathComponent("markdown", isDirectory: true), withIntermediateDirectories: true)
        try "daemon-sqlite".write(to: daemonGroupDir.appendingPathComponent("workspace.sqlite"), atomically: true, encoding: .utf8)
        try "# From Daemon\n".write(to: daemonGroupDir.appendingPathComponent("markdown/server.md"), atomically: true, encoding: .utf8)

        let report = MacUnsandboxedMigration.migrateIfNeeded(
            paths: paths,
            preferences: defaults,
            bookmarkValidator: { $0 == validBookmarkData }
        )

        XCTAssertEqual(report.phase, .completed)
        XCTAssertEqual(report.migratedContainerGroups, [containerGroupID])
        XCTAssertEqual(report.migratedDaemonGroups, [daemonGroupID])
        XCTAssertTrue(report.destinationConflicts.isEmpty)
        XCTAssertEqual(report.staleBookmarkKeys, ["folder-bookmark-stale"])

        // Both groups exist in destination registry and their notes/SQLite are intact.
        let destReg = try GroupRegistryStore(storageDirectory: paths.destinationAppSupport).load()
        XCTAssertEqual(destReg.groups.count, 2)
        XCTAssertNotNil(destReg.entry(forGroupID: containerGroupID))
        XCTAssertNotNil(destReg.entry(forGroupID: daemonGroupID))

        let destContainerNote = containerLoc.directory(in: paths.destinationAppSupport).appendingPathComponent("notes/welcome.md")
        XCTAssertEqual(try String(contentsOf: destContainerNote, encoding: .utf8), "# From Container\n")

        let destDaemonNote = WorkspaceLocation.workspace(daemonGroupID)
            .directory(in: paths.destinationAppSupport)
            .appendingPathComponent("notes/server.md")
        XCTAssertEqual(try String(contentsOf: destDaemonNote, encoding: .utf8), "# From Daemon\n")

        // Preferences migrated; stale bookmark withheld and recorded; NS* key skipped.
        XCTAssertEqual(defaults.string(forKey: "spiti.theme"), "warm")
        XCTAssertEqual(defaults.data(forKey: "folder-bookmark-good"), validBookmarkData)
        XCTAssertNil(defaults.data(forKey: "folder-bookmark-stale"))
        XCTAssertNil(defaults.object(forKey: "NSWindow Frame Main"))
        XCTAssertEqual(defaults.stringArray(forKey: MacUnsandboxedMigration.staleBookmarksDefaultsKey), ["folder-bookmark-stale"])

        // Source files remain untouched and recoverable.
        XCTAssertTrue(fm.fileExists(atPath: containerWorkDir.appendingPathComponent("notes/welcome.md").path))
        XCTAssertTrue(fm.fileExists(atPath: daemonGroupDir.appendingPathComponent("markdown/server.md").path))
    }

    func testInterruptedMigrationRetriesTwiceIdempotently() throws {
        let paths = makePaths()
        let fm = FileManager.default

        let groupID = UUID()
        let loc = WorkspaceLocation.workspace(groupID)
        let srcDir = loc.directory(in: paths.containerAppSupport)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try "sqlite-v1".write(to: srcDir.appendingPathComponent("workspace.sqlite"), atomically: true, encoding: .utf8)
        var reg = GroupRegistry()
        reg.upsert(location: loc, groupID: groupID, name: "Personal", memberCount: 1, activatedAt: Date())
        try GroupRegistryStore(storageDirectory: paths.containerAppSupport).save(reg)

        // Simulate a prior run that crashed mid-way (in_progress state + partially copied folder).
        try fm.createDirectory(at: paths.destinationAppSupport, withIntermediateDirectories: true)
        let partialState = MacUnsandboxedMigrationReport(
            phase: .inProgress,
            migratedContainerGroups: [],
            migratedDaemonGroups: [],
            migratedPreferenceKeys: [],
            destinationConflicts: [],
            staleBookmarkKeys: [],
            completedAt: nil
        )
        let stateURL = paths.destinationAppSupport.appendingPathComponent(MacUnsandboxedMigration.stateFileName)
        try JSONEncoder().encode(partialState).write(to: stateURL)

        // Retry 1 completes the migration.
        let firstRetry = MacUnsandboxedMigration.migrateIfNeeded(paths: paths, preferences: defaults)
        XCTAssertEqual(firstRetry.phase, .completed)
        XCTAssertEqual(firstRetry.migratedContainerGroups, [groupID])

        // Retry 2 is a pure idempotent no-op with identical registry state.
        let secondRetry = MacUnsandboxedMigration.migrateIfNeeded(paths: paths, preferences: defaults)
        XCTAssertEqual(secondRetry.phase, .completed)
        XCTAssertEqual(secondRetry.migratedContainerGroups, [groupID])

        let destReg = try GroupRegistryStore(storageDirectory: paths.destinationAppSupport).load()
        XCTAssertEqual(destReg.groups.count, 1)
    }

    func testDestinationConflictPreservesExistingDestination() throws {
        let paths = makePaths()
        let fm = FileManager.default

        let sharedGroupID = UUID()
        let loc = WorkspaceLocation.workspace(sharedGroupID)

        // Existing destination group.
        let dstDir = loc.directory(in: paths.destinationAppSupport)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try "dest-newer".write(to: dstDir.appendingPathComponent("workspace.sqlite"), atomically: true, encoding: .utf8)
        var dstReg = GroupRegistry()
        dstReg.upsert(location: loc, groupID: sharedGroupID, name: "Destination Name", memberCount: 2, activatedAt: Date())
        try GroupRegistryStore(storageDirectory: paths.destinationAppSupport).save(dstReg)

        // Older container copy of the same group ID.
        let srcDir = loc.directory(in: paths.containerAppSupport)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try "src-older".write(to: srcDir.appendingPathComponent("workspace.sqlite"), atomically: true, encoding: .utf8)
        var srcReg = GroupRegistry()
        srcReg.upsert(location: loc, groupID: sharedGroupID, name: "Container Name", memberCount: 1, activatedAt: Date())
        try GroupRegistryStore(storageDirectory: paths.containerAppSupport).save(srcReg)

        let report = MacUnsandboxedMigration.migrateIfNeeded(paths: paths, preferences: defaults)
        XCTAssertEqual(report.phase, .completed)
        XCTAssertEqual(report.destinationConflicts, [sharedGroupID])
        XCTAssertEqual(try String(contentsOf: dstDir.appendingPathComponent("workspace.sqlite"), encoding: .utf8), "dest-newer")
        XCTAssertEqual(try String(contentsOf: srcDir.appendingPathComponent("workspace.sqlite"), encoding: .utf8), "src-older")
    }
}
#endif
