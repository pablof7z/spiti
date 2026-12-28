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
    func testMacAppCommandDecodesRunAndRejectsDeletedVerbs() throws {
        let runJSON = #"{"command":"run","params":{"id":"workspace.open-uri","arguments":{"uri":"spiti://local/projects/spiti","disposition":"split-right","split-size":"33%"},"activate":false}}"#
        let decoded = try JSONDecoder().decode(MacAppCommand.self, from: Data(runJSON.utf8))
        guard case .run(let run) = decoded else {
            return XCTFail("Expected .run command")
        }
        XCTAssertEqual(run.id, CommandID.openURI)
        XCTAssertEqual(run.arguments["uri"], .string("spiti://local/projects/spiti"))
        XCTAssertEqual(run.arguments[CommandParameterID.disposition], .string("split-right"))
        XCTAssertEqual(run.arguments[CommandParameterID.splitSize], .string("33%"))
        XCTAssertFalse(run.activate)

        for removed in [
            #"{"command":"open-folder","params":{"folder":"/Users/pablo/src"}}"#,
            #"{"command":"open-uri","params":{"uri":"https://example.com"}}"#,
            #"{"command":"navigate","params":{"path":"/projects/spiti"}}"#,
        ] {
            XCTAssertThrowsError(
                try JSONDecoder().decode(MacAppCommand.self, from: Data(removed.utf8)),
                "Expected deleted verb to be rejected: \(removed)"
            )
        }
    }

    @MainActor
    func testWorkspacePoolHandleRunOpenURIRouting() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-open-uri-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        pool.registerPoolAppCommands()
        var openedSystemURLs: [URL] = []
        var systemOpenResult = true
        pool.openSystemURL = { url in
            openedSystemURLs.append(url)
            return systemOpenResult
        }

        // 1. System URI succeeds and fails cleanly with ZERO open windows (never opens a window).
        let mailOK = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: ["uri": .string("mailto:alice@example.com")]
        )))
        XCTAssertTrue(mailOK.ok)
        XCTAssertEqual(openedSystemURLs.map(\.absoluteString), ["mailto:alice@example.com"])
        XCTAssertNil(pool.pendingDeepLinkDelivery)

        systemOpenResult = false
        let mailFail = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: ["uri": .string("mailto:bob@example.com")]
        )))
        XCTAssertFalse(mailFail.ok)
        XCTAssertTrue(mailFail.error?.contains("No handler available") == true)
        systemOpenResult = true
        openedSystemURLs.removeAll()

        // 2. Invalid spiti:// URI is rejected without calling openSystemURL.
        let unsupported = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: ["uri": .string("spiti://folder")]
        )))
        XCTAssertFalse(unsupported.ok)
        XCTAssertTrue(openedSystemURLs.isEmpty)

        // Register a primary window for in-app routing tests.
        let primaryID = UUID()
        pool.registerWindow(
            primaryID, location: .legacyRoot, isActive: true,
            windowSceneID: "local-dir-uri-test-\(primaryID.uuidString)"
        )

        // 3. Explicit unlinked opaque workspace returns failure instead of falling back to active workspace.
        let unknownAddr = SpitiWorkspaceAddress.forGroupID(UUID()).hostString
        let unlinked = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: ["uri": .string("spiti://\(unknownAddr)/projects/spiti")]
        )))
        XCTAssertFalse(unlinked.ok)
        XCTAssertTrue(unlinked.error?.contains("not linked") == true)

        // 4. Local spiti:// note link preserves itemID and applies command disposition override.
        let noteResp = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: [
                "uri": .string("spiti://local/projects/spiti?item=todo-42&disposition=split-left"),
                CommandParameterID.disposition: .string(OpenDisposition.newTab.wireValue),
            ]
        )))
        XCTAssertTrue(noteResp.ok)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.windowID, primaryID)
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.path, "/projects/spiti")
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.itemID, "todo-42")
        XCTAssertEqual(pool.pendingDeepLinkDelivery?.deepLink.disposition, .newTab)

        // 5. A web URI is placed by the receiving scene.
        final class RecordingDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var opened: [(uri: String, disposition: OpenDisposition?, splitSize: SplitPaneSize?, dismissOverlays: Bool)] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                XCTAssertEqual(target, .command(id: CommandID.openURI))
                guard let uri = input.stringArgument("uri") else {
                    return .failed(reason: "Missing URI.")
                }
                let disp = OpenDisposition(wireValue: input.stringArgument(CommandParameterID.disposition))
                let size = SplitPaneSize.parse(input.stringArgument(CommandParameterID.splitSize))
                opened.append((uri, disp, size, input.dismissNavigationOverlays))
                return .executed(CommandOutputSchemas.workspaceObjectValue(path: nil, uri: uri, pane: "pane-1"))
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Rec", subtitle: nil, systemImage: "command", isStale: false)
            }
        }
        let isolatedRouter = WorkspaceCommandRouter()
        pool.commandRouter = isolatedRouter
        pool.registerPoolAppCommands()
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

        let webResp = await pool.handleCommand(.run(MacAppRunCommand(
            id: CommandID.openURI,
            activate: false,
            arguments: [
                "uri": .string("https://example.com/docs"),
                CommandParameterID.disposition: .string(OpenDisposition.splitRight.wireValue),
                CommandParameterID.splitSize: .string("33%"),
            ]
        )))
        XCTAssertTrue(webResp.ok)
        XCTAssertEqual(recorder.opened.last?.uri, "https://example.com/docs")
        XCTAssertEqual(recorder.opened.last?.disposition, .splitRight)
        XCTAssertEqual(recorder.opened.last?.splitSize, .fraction(0.33))
    }

    @MainActor
    func testMacSceneOpenURIDispatchesLogicalPathDirectlyToSceneDispatcher() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-scene-open-uri-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class SceneRecordingDispatcher: WorkspaceCommandDispatcher, CommandTargetCatalog {
            var dispatched: [(target: CommandTarget, input: CommandInvocationInput)] = []
            func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
                dispatched.append((target, input))
                let uri = input.stringArgument("uri")
                return .executed(CommandOutputSchemas.workspaceObjectValue(path: uri, uri: uri, pane: "pane-1"))
            }
            func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
                ResolvedCommandTargetInfo(title: "Scene", subtitle: nil, systemImage: "command", isStale: false)
            }
        }

        let pool = WorkspacePool(storageDirectory: dir, sharingEnabled: false)
        let isolatedRouter = WorkspaceCommandRouter()
        pool.commandRouter = isolatedRouter
        pool.registerPoolAppCommands()

        let windowID = UUID()
        let sceneID = "scene-open-uri-\(windowID.uuidString)"
        // Simulate applySession running before WindowSceneAccessor delivers windowSceneID.
        pool.registerWindow(windowID, location: .legacyRoot, isActive: true, windowSceneID: nil)

        let recorder = SceneRecordingDispatcher()
        let token = isolatedRouter.register(
            sceneID: sceneID,
            dispatcher: recorder,
            capabilities: CommandMenuCapabilities(hasActiveWorkspace: true),
            catalog: recorder
        )
        defer { isolatedRouter.unregister(sceneID: sceneID, token: token) }

        let sourcePaneID = UUID()
        var input = CommandInvocationInput.interactive(arguments: [
            OpenURIArguments.Parameter.uri.rawValue: .string("/projects/cauce/work/workflows/stop-hook-irk-logger"),
            OpenURIArguments.Parameter.target.rawValue: .string("notes-pane"),
            CommandParameterID.disposition: .string(OpenDisposition.splitRight.wireValue),
            CommandParameterID.splitSize: .string("40%"),
        ])
        input.sourcePaneID = sourcePaneID

        let result = await isolatedRouter.dispatch(
            .command(id: CommandID.openURI),
            input: input,
            sceneID: sceneID
        )
        XCTAssertTrue(result.isExecuted)
        XCTAssertEqual(recorder.dispatched.count, 1)
        XCTAssertEqual(recorder.dispatched.first?.target, .command(id: CommandID.openURI))
        XCTAssertEqual(
            recorder.dispatched.first?.input.stringArgument(OpenURIArguments.Parameter.uri.rawValue),
            "/projects/cauce/work/workflows/stop-hook-irk-logger"
        )
        XCTAssertEqual(
            recorder.dispatched.first?.input.stringArgument(OpenURIArguments.Parameter.target.rawValue),
            "notes-pane"
        )
        XCTAssertEqual(
            recorder.dispatched.first?.input.stringArgument(CommandParameterID.disposition),
            OpenDisposition.splitRight.wireValue
        )
        XCTAssertEqual(
            recorder.dispatched.first?.input.stringArgument(CommandParameterID.splitSize),
            "40%"
        )
        XCTAssertEqual(recorder.dispatched.first?.input.sourcePaneID, sourcePaneID)

        // Late windowSceneID binding updates windowRegistry reverse lookup.
        XCTAssertNil(pool.windowRegistry.windowID(for: sceneID))
        pool.registerWindow(windowID, location: .legacyRoot, isActive: true, windowSceneID: sceneID)
        XCTAssertEqual(pool.windowRegistry.windowID(for: sceneID), windowID)
        XCTAssertEqual(pool.windowRegistry.sceneID(for: windowID), sceneID)
    }
    #endif
}
