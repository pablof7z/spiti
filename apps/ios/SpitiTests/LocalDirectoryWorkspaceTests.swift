import Foundation
import NotesPeer
import SpitiPluginKit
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

    func testMacAppCommandDecodesOpenURIAndRejectsDisallowedOrInvalidInputs() throws {
        let cases: [(String, MacAppOpenURICommand)] = [
            (
                #"{"command":"open-uri","params":{"uri":"spiti://personal/projects/spiti","disposition":"new-tab","activate":false}}"#,
                MacAppOpenURICommand(uri: "spiti://personal/projects/spiti", disposition: .newTab, activate: false)
            ),
            (
                #"{"command":"open-uri","params":{"uri":"https://example.com/docs?q=1","disposition":"split-right"}}"#,
                MacAppOpenURICommand(uri: "https://example.com/docs?q=1", disposition: .split(.right), activate: true)
            ),
            (
                #"{"command":"open-uri","params":{"uri":"tts29://item/00000000-0000-0000-0000-000000000001"}}"#,
                MacAppOpenURICommand(uri: "tts29://item/00000000-0000-0000-0000-000000000001", disposition: nil, activate: true)
            ),
            (
                #"{"command":"open-uri","params":{"uri":"mailto:alice@example.com","activate":false}}"#,
                MacAppOpenURICommand(uri: "mailto:alice@example.com", disposition: nil, activate: false)
            ),
        ]
        for (json, expected) in cases {
            let decoded = try JSONDecoder().decode(MacAppCommand.self, from: Data(json.utf8))
            XCTAssertEqual(decoded, .openURI(expected))
        }

        let rejected = [
            #"{"command":"open-uri","params":{"uri":"javascript:alert(1)"}}"#,
            #"{"command":"open-uri","params":{"uri":"data:text/html,<h1>hi</h1>"}}"#,
            #"{"command":"open-uri","params":{"uri":"   "}}"#,
            #"{"command":"open-uri","params":{}}"#,
            #"{"command":"open-uri","params":{"uri":"https://example.com","disposition":"bogus"}}"#,
        ]
        for json in rejected {
            XCTAssertThrowsError(
                try JSONDecoder().decode(MacAppCommand.self, from: Data(json.utf8)),
                "Expected rejection for \(json)"
            )
        }
    }

    @MainActor
    func testWorkspacePoolHandleOpenURICommandRouting() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-open-uri-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        var openedSystemURLs: [URL] = []
        var systemOpenResult = true
        pool.openSystemURL = { url in
            openedSystemURLs.append(url)
            return systemOpenResult
        }

        // 1. System URI succeeds and fails cleanly with ZERO open windows (never opens a window).
        let mailOK = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "mailto:alice@example.com",
            activate: false
        )))
        XCTAssertTrue(mailOK.ok)
        XCTAssertEqual(openedSystemURLs.map(\.absoluteString), ["mailto:alice@example.com"])
        XCTAssertNil(pool.pendingDeepLinkDelivery)

        systemOpenResult = false
        let mailFail = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "mailto:bob@example.com",
            activate: false
        )))
        XCTAssertFalse(mailFail.ok)
        XCTAssertTrue(mailFail.error?.contains("No handler available") == true)
        systemOpenResult = true
        openedSystemURLs.removeAll()

        // 2. Unknown/unsupported spiti:// URI is rejected without calling openSystemURL.
        let unsupported = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "spiti://folder",
            activate: false
        )))
        XCTAssertFalse(unsupported.ok)
        XCTAssertTrue(openedSystemURLs.isEmpty)

        // Register a primary window for in-app routing tests.
        let primaryID = UUID()
        pool.registerWindow(
            primaryID, location: .legacyRoot, isActive: true,
            windowSceneID: "local-dir-uri-test-\(primaryID.uuidString)"
        )

        // 3. Explicit unlinked workspace returns failure instead of falling back to active workspace.
        let unlinked = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "spiti://unlinked-group/projects/spiti",
            activate: false
        )))
        XCTAssertFalse(unlinked.ok)
        XCTAssertTrue(unlinked.error?.contains("not linked") == true)

        // 4. Local spiti:// note link preserves itemID and applies command disposition override.
        let noteResp = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "spiti://local/projects/spiti?item=todo-42&disposition=split-left",
            disposition: .newTab,
            activate: false
        )))
        XCTAssertTrue(noteResp.ok)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.windowID, primaryID)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.path, "/projects/spiti")
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.itemID, "todo-42")
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.disposition, .newTab)

        // 5. Web URI routes through `workspace.open-uri` on WorkspaceCommandRouter and --new-window routes to detached open.
        final class RecordingDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatched: [(CommandTarget, CommandInvocationInput)] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                dispatched.append((target, input))
                return .executed(.object(["pane": .string("pane-1"), "uri": input.arguments["uri"] ?? .null]))
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Rec", subtitle: nil, systemImage: "command", isStale: false)
            }
        }
        let isolatedRouter = WorkspaceCommandRouter()
        pool.commandRouter = isolatedRouter
        let recorder = RecordingDispatcher()
        let recToken = isolatedRouter.register(
            sceneID: "local-dir-uri-test-\(primaryID.uuidString)",
            dispatcher: recorder,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true),
            catalog: recorder
        )
        defer {
            isolatedRouter.unregister(sceneID: "local-dir-uri-test-\(primaryID.uuidString)", token: recToken)
        }

        let webResp = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "https://example.com/docs",
            disposition: .split(.right),
            activate: false
        )))
        XCTAssertTrue(webResp.ok)
        XCTAssertEqual(recorder.dispatched.last?.0, .command(id: CommandID.openURI))
        XCTAssertEqual(recorder.dispatched.last?.1.stringArgument("uri"), "https://example.com/docs")
        XCTAssertEqual(recorder.dispatched.last?.1.disposition, .split(.right))

        let webNewWin = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "https://example.com/window",
            disposition: .newWindow,
            activate: false
        )))
        XCTAssertTrue(webNewWin.ok)
        XCTAssertEqual(recorder.dispatched.last?.1.disposition, .newWindow)
        XCTAssertEqual(recorder.dispatched.last?.1.resolvedURI?.destination, .browser)

        let webDefault = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "https://example.com/default", activate: false
        )))
        XCTAssertTrue(webDefault.ok)
        XCTAssertEqual(recorder.dispatched.last?.1.disposition, .newTab)

        // 6. Plugin URI routes to .plugin delivery (and --new-window to detached plugin pane).
        let stubPane = PluginURLPane(
            descriptor: PluginPaneDescriptor(
                pluginID: "demo-plugin",
                paneKind: "item",
                payloadJSON: #"{"id":"abc"}"#,
                title: "Demo Item",
                systemImage: "sparkles"
            ),
            actionTitle: "Open Demo"
        )
        pool.resolveWorkspaceURL = { address, _ in
            WorkspaceNavigator.resolveURL(address) { url in
                url.scheme == "demo" ? .pane(stubPane) : .unhandled
            }
        }
        let pluginResp = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "demo://item/abc",
            disposition: .newTab,
            activate: false
        )))
        XCTAssertTrue(pluginResp.ok)
        XCTAssertEqual(recorder.dispatched.last?.0, .command(id: CommandID.openURI))
        XCTAssertEqual(recorder.dispatched.last?.1.stringArgument("uri"), "demo://item/abc")
        XCTAssertEqual(recorder.dispatched.last?.1.disposition, .newTab)

        let pluginNewWin = await pool.handleCommand(.openURI(MacAppOpenURICommand(
            uri: "demo://item/abc",
            disposition: .newWindow,
            activate: false
        )))
        XCTAssertTrue(pluginNewWin.ok)
        XCTAssertEqual(recorder.dispatched.last?.1.disposition, .newWindow)
        XCTAssertEqual(recorder.dispatched.last?.1.resolvedURI?.destination, .plugin(stubPane))
    }
    #endif
}
