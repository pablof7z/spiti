import Foundation
import NotesPeer
import XCTest
@testable import Spiti

@MainActor
final class LocalDirectoryWorkspaceTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-local-dir-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testWorkspaceLocationAndRegistryRoundTripWithLocalFolder() throws {
        let storageDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: storageDir) }

        let groupID = UUID()
        var registry = GroupRegistry()
        registry.upsert(
            location: .workspace(groupID),
            groupID: groupID,
            name: "Personal",
            memberCount: 2
        )
        registry.upsert(
            location: .localFolder("k7m3p9x2"),
            groupID: nil,
            name: "src",
            memberCount: 0,
            localFolderPath: "/Users/example/src"
        )

        let store = GroupRegistryStore(storageDirectory: storageDir)
        try store.save(registry)
        let loaded = try store.load()

        XCTAssertEqual(loaded.groups.count, 2)
        let local = try XCTUnwrap(loaded.entry(forLocation: .localFolder("k7m3p9x2")))
        XCTAssertTrue(local.isLocalOnly)
        XCTAssertFalse(local.isSynced)
        XCTAssertNil(local.groupID)
        XCTAssertEqual(local.localFolderPath, "/Users/example/src")

        // Component prefix matching isolates siblings with shared prefixes
        let matchedExact = loaded.matchEnclosingLocalFolder(for: "/Users/example/src")
        XCTAssertEqual(matchedExact?.0.location, .localFolder("k7m3p9x2"))
        XCTAssertNil(matchedExact?.1)

        let matchedNested = loaded.matchEnclosingLocalFolder(for: "/Users/example/src/docs/plan.md")
        XCTAssertEqual(matchedNested?.0.location, .localFolder("k7m3p9x2"))
        XCTAssertEqual(matchedNested?.1, "docs/plan.md")

        XCTAssertNil(loaded.matchEnclosingLocalFolder(for: "/Users/example/src2"))
        XCTAssertNil(loaded.matchEnclosingLocalFolder(for: "/Users/example/src-extra/README.md"))
    }

    func testOpenLocalFolderReusesSymlinkIdentitySkipsBlobsAndPromotesIdempotently() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storageDir = tempRoot.appendingPathComponent("app-storage", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("my-repo", isDirectory: true)
        let siblingDir = tempRoot.appendingPathComponent("my-repo-sibling", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        let nodeModules = repoDir.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModules, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)

        try "# Repo\n![Hero](docs/hero.png)\n".write(
            to: repoDir.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(
            to: docsDir.appendingPathComponent("hero.png")
        )
        try "# Dep\n".write(
            to: nodeModules.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )
        try "# Sibling\n".write(
            to: siblingDir.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )

        let symlinkURL = tempRoot.appendingPathComponent("repo-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: repoDir)

        let suiteName = "spiti.localdir.test.\(UUID().uuidString)"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { prefs.removePersistentDomain(forName: suiteName) }

        let pool = WorkspacePool(storageDirectory: storageDir, preferences: prefs, sharingEnabled: false)
        let opened1 = try await pool.openLocalFolder(at: repoDir)
        XCTAssertTrue(opened1.location.isLocalFolder)
        XCTAssertNil(opened1.session.store.groupID)
        XCTAssertFalse(opened1.session.isLinked)

        // Ignored node_modules excluded, README indexed
        let notePaths = try opened1.session.store.notes.notes().map(\.path)
        XCTAssertEqual(notePaths, ["README.md"])

        // Direct on-disk asset resolution works with ZERO blob copies in metadata state dir
        let stateDir = opened1.location.directory(in: storageDir)
        let blobsDir = stateDir.appendingPathComponent("blobs", isDirectory: true)
        let blobEntries = (try? FileManager.default.contentsOfDirectory(atPath: blobsDir.path)) ?? []
        XCTAssertTrue(blobEntries.isEmpty)

        let resolvedHero = opened1.session.store.localAssetURL(for: "docs/hero.png")
        XCTAssertNotNil(resolvedHero)
        XCTAssertEqual(
            resolvedHero?.resolvingSymlinksInPath().path,
            docsDir.appendingPathComponent("hero.png").resolvingSymlinksInPath().path
        )

        // Opening via symlink reuses the EXACT same workspace identity
        let openedViaLink = try await pool.openLocalFolder(at: symlinkURL)
        XCTAssertEqual(openedViaLink.location, opened1.location)

        // Sibling with shared name prefix gets a distinct workspace identity
        let openedSibling = try await pool.openLocalFolder(at: siblingDir)
        XCTAssertNotEqual(openedSibling.location, opened1.location)

        // In-place promotion to sync is idempotent and preserves workspace identity
        let promoted1 = try await pool.promoteLocalWorkspaceToSync(
            location: opened1.location,
            name: "My Synced Repo",
            displayName: "Pablo"
        )
        let promotedGroupID = try XCTUnwrap(promoted1.store.groupID)
        XCTAssertEqual(promoted1.store.groupName, "My Synced Repo")

        // Retry promotion does not duplicate registry entry or change groupID
        let promoted2 = try await pool.promoteLocalWorkspaceToSync(
            location: opened1.location,
            name: "My Synced Repo",
            displayName: "Pablo"
        )
        XCTAssertEqual(promoted2.store.groupID, promotedGroupID)
        XCTAssertEqual(
            pool.groupRegistry.groups.filter { $0.location == opened1.location }.count,
            1
        )
    }

    func testFolderDeepLinkParsing() throws {
        let url = try XCTUnwrap(URL(string: "spiti://folder?path=/Users/pablo/src&file=README.md&create=1&disposition=new-window"))
        let parsed = try XCTUnwrap(SpitiFolderDeepLink(url: url))
        XCTAssertEqual(parsed.folderPath, "/Users/pablo/src")
        XCTAssertEqual(parsed.relativePath, "README.md")
        XCTAssertTrue(parsed.createIfMissing)
        XCTAssertEqual(parsed.disposition, .newWindow)
    }

    #if targetEnvironment(macCatalyst)
    func testMacAppCommandDecodesOpenFolder() throws {
        let json = #"{"command":"open-folder","params":{"folder":"/Users/pablo/src","path":"docs/plan.md","createIfMissing":true,"disposition":"new-tab","activate":false}}"#
        let decoded = try JSONDecoder().decode(MacAppCommand.self, from: Data(json.utf8))
        XCTAssertEqual(
            decoded,
            .openFolder(MacAppOpenFolderCommand(
                folder: "/Users/pablo/src",
                path: "docs/plan.md",
                createIfMissing: true,
                disposition: .newTab,
                activate: false
            ))
        )
    }
    #endif
}
