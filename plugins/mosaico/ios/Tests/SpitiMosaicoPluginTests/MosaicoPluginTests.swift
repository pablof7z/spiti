import Combine
@testable import SpitiMosaicoPlugin
import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest

@MainActor
private final class MockMosaicoWorkspaceHost: PluginWorkspaceHost {
    unowned let owner: MockMosaicoHostContext
    init(owner: MockMosaicoHostContext) { self.owner = owner }

    func pathExists(_ logicalPath: String) -> Bool { owner.existingPaths.contains(logicalPath) }
    func workspaceURI(forLogicalPath logicalPath: String) -> String? { nil }
    func noteSummary(for logicalPath: String) -> PluginNoteSummary? {
        guard let props = owner.properties[logicalPath] else { return nil }
        return PluginNoteSummary(logicalPath: logicalPath, title: logicalPath, properties: props)
    }
    func noteBody(for logicalPath: String) -> String? { nil }
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] {
        owner.bindingsByPropertyKey[propertyKey] ?? []
    }
    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> PluginNoteSummary? { nil }
    func noteIcon(for logicalPath: String) -> PluginIcon? { nil }
    func searchNotes(query: String, limit: Int) -> [PluginNoteSummary] { [] }
    func setNoteProperty(for logicalPath: String, key: String, value: String) throws {}
    func removeNoteProperty(for logicalPath: String, key: String) throws {}
    func createNote(at logicalPath: String, content: String) throws -> String { logicalPath }
    func canArchive(_ logicalPath: String) -> Bool { false }
    func setArchived(_ archived: Bool, for logicalPath: String) throws {}
}

@MainActor
private final class MockMosaicoNavigationHost: PluginNavigationHost {
    unowned let owner: MockMosaicoHostContext
    init(owner: MockMosaicoHostContext) { self.owner = owner }

    func openPath(_ logicalPath: String, disposition: Disposition?) {
        owner.openedPaths.append(logicalPath)
        owner.openedDispositions.append(disposition)
    }
    func openURL(_ url: URL) {}
    @discardableResult
    func openPluginTarget(_ target: PluginNavigationTarget, disposition: Disposition?, revealIfOpen: Bool) -> String? { nil }
}

@MainActor
private final class MockMosaicoHostContext: PluginHostContext {
    private lazy var mockWorkspace = MockMosaicoWorkspaceHost(owner: self)
    private lazy var mockNavigation = MockMosaicoNavigationHost(owner: self)
    var workspace: any PluginWorkspaceHost { mockWorkspace }
    var navigation: any PluginNavigationHost { mockNavigation }
    var mounts: [PluginMountPoint] = [
        PluginMountPoint(
            mountID: "spiti-mosaico",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            title: "mosaico",
            pluginID: "mosaico",
            available: true
        )
    ]
    var properties: [String: [String: String]] = [:]
    var existingPaths: Set<String> = ["/projects/spiti", "/projects/spiti/mosaico"]
    var selectedLogicalPath: String? = "/projects/spiti"
    var openedPaths: [String] = []
    var openedDispositions: [Disposition?] = []
    var invokedActions: [(String, String, String)] = []
    var saveMountHandler: ((String, String, PluginMountBinding?, String?, String) throws -> PluginMountBinding)?
    var canonicalMountPaths: [String: String] = [:]
    var requestedMountScope: String?
    var activeGroupID: String? = "synthetic-group-a"
    var groupMembers: [PluginGroupMember] = []
    var upsertedMembers: [(String, String, String?)] = []
    var removedMemberIDs: [String] = []
    var presentedSheetCount = 0
    var dismissedSheetCount = 0
    var autoDismissPresentedSheet = false
    var lastSheetDismiss: (@MainActor () -> Void)?
    var localConfigByPlugin: [String: String] = [:]
    var localStore: SpitiLocalStore = SpitiLocalStore(secrets: InMemorySecretStorage())
    var bindingsByPropertyKey: [String: [(logicalPath: String, value: String)]] = [:]
    var queryHandler: ((String, String, String) async throws -> Data)?
    var waitStreamHandler: ((String, String, UInt64) async throws -> UInt64)?
    var catalog = MosaicoCatalog(
        workspaces: ["household", "mosaico", "tmp"],
        channels: [
            MosaicoCatalogChannel(path: "#household", workspace: "household", about: "Root"),
            MosaicoCatalogChannel(path: "#household/android", workspace: "household", about: "Android parity"),
            MosaicoCatalogChannel(path: "#mosaico", workspace: "mosaico", about: "Fabric"),
            MosaicoCatalogChannel(path: "#tmp", workspace: "tmp", about: ""),
        ]
    )

    func setPluginLocalConfig<T: Encodable>(_ value: T, for pluginID: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        localConfigByPlugin[pluginID] = String(decoding: data, as: UTF8.self)
    }

    func queryPlugin<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        pluginID: String,
        queryID: String,
        params: Request,
        as responseType: Response.Type
    ) async throws -> Response {
        let paramsData = try JSONEncoder().encode(params)
        let paramsJSON = String(decoding: paramsData, as: UTF8.self)
        let data: Data
        if let queryHandler {
            data = try await queryHandler(pluginID, queryID, paramsJSON)
        } else if pluginID == "mosaico" && queryID == "catalog" {
            data = try JSONEncoder().encode(catalog)
        } else {
            throw PluginTransportError.unsupported
        }
        return try JSONDecoder().decode(responseType, from: data)
    }

    func waitPluginStreamChange(pluginID: String, streamID: String, afterRev: UInt64) async throws -> UInt64 {
        if let waitStreamHandler {
            return try await waitStreamHandler(pluginID, streamID, afterRev)
        }
        try await Task.sleep(for: .seconds(60))
        return afterRev + 1
    }

    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> PluginGroupMember {
        upsertedMembers.append((stableKey, name, detail))
        let member = PluginGroupMember(id: stableKey, name: name, detail: detail)
        if !groupMembers.contains(where: { $0.id == member.id }) {
            groupMembers.append(member)
        }
        return member
    }

    func removeGroupMember(id: String) throws {
        removedMemberIDs.append(id)
        groupMembers.removeAll { $0.id == id }
    }

    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        requestedMountScope = relativeTo
        return try XCTUnwrap(canonicalMountPaths[path])
    }

    func saveMountOptions<Edits: Encodable & Sendable>(
        expectedGroupID: String,
        pluginID: String,
        original: PluginMountBinding?,
        path: String?,
        edits: Edits
    ) async throws -> PluginMountBinding {
        let save = try XCTUnwrap(saveMountHandler)
        let editsData = try JSONEncoder().encode(edits)
        let editsJSON = String(decoding: editsData, as: UTF8.self)
        return try save(expectedGroupID, pluginID, original, path, editsJSON)
    }

    func presentSheet(_ view: AnyView) {
        presentedSheetCount += 1
    }

    func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?) {
        presentedSheetCount += 1
        lastSheetDismiss = onDismiss
        if autoDismissPresentedSheet {
            onDismiss?()
        }
    }

    func dismissSheet() {
        dismissedSheetCount += 1
    }

    func mountPoints(for pluginID: String) -> [PluginMountPoint] {
        mounts.filter { $0.pluginID == pluginID }
    }

    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> PluginVirtualPage {
        PluginVirtualPage(nodes: [], nextCursor: nil)
    }

    func readVirtualResource<T: Decodable & Sendable>(
        _ type: T.Type,
        at logicalPath: String
    ) async throws -> TypedVirtualResource<T> {
        throw NSError(domain: "Mock", code: 1, userInfo: [NSLocalizedDescriptionKey: "offline"])
    }

    func invokeVirtualAction<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        at logicalPath: String,
        actionID: String,
        payload: Request,
        returning responseType: Response.Type
    ) async throws -> TypedPluginActionResult<Response> {
        let data = try JSONEncoder().encode(payload)
        invokedActions.append((logicalPath, actionID, String(decoding: data, as: UTF8.self)))
        return TypedPluginActionResult(message: "sent", updated: nil)
    }

    func pollVirtualDelta<T: Decodable & Sendable>(
        _ type: T.Type,
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32
    ) async throws -> TypedVirtualDelta<T>? {
        nil
    }
}

@MainActor
final class MosaicoPluginTests: XCTestCase {
    private func hostInWindow<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (window, controller)
    }

    private func collectSubviews(in root: UIView) -> [UIView] {
        var out: [UIView] = [root]
        for sub in root.subviews {
            out.append(contentsOf: collectSubviews(in: sub))
        }
        return out
    }

    func testMosaicoChannelViewMountsNativeListPickerAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let payload = MosaicoChannelPayload(
            channel: "#household/android",
            onlineAgents: [MosaicoSessionSummary(handle: "meadow-codex", agent: "codex", state: "working", title: "Android")],
            messages: [MosaicoMessage(id: "m1", from: "meadow-codex", recipients: [], body: "Build green", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", context: ctx, initialPayload: payload)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UIScrollView })
        XCTAssertTrue(v1.contains { $0 is UITextView || $0 is UITextField })

        let (w2, c2) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", context: ctx, initialError: "Daemon offline")
        )
        defer { w2.isHidden = true }
        XCTAssertFalse(collectSubviews(in: c2.view).isEmpty)
    }

    func testMosaicoSessionViewMountsNativeListComposerAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let session = MosaicoSessionPayload(
            handle: "quill-964-agy",
            agent: "agy",
            state: "working",
            title: "Plugins",
            channels: ["#household"],
            messages: [MosaicoMessage(id: "m1", from: "quill-964-agy", recipients: [], body: "Working", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoSessionView(logicalPath: "/projects/spiti/mosaico/sessions/quill-964-agy", context: ctx, initialPayload: session)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UIScrollView })
        XCTAssertTrue(v1.contains { $0 is UITextView || $0 is UITextField })
    }

    func testMosaicoRosterViewMountsNativeListAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: [MosaicoPermanentAgent(slug: "work-organizer-pi", harness: "pi")]
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterView(logicalPath: "/projects/spiti/mosaico", context: ctx, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertTrue(collectSubviews(in: c1.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testMosaicoIndexListViewMountsNativeListAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let nodes = [
            PluginVirtualNode(
                logicalPath: "/projects/spiti/mosaico/channels/household",
                relPath: "channels/household",
                title: "#household",
                resourceKind: "mosaico.channel",
                isContainer: false,
                badgeText: "2"
            )
        ]
        let (w1, c1) = hostInWindow(
            MosaicoIndexListView(logicalPath: "/projects/spiti/mosaico/channels", title: "Channels", context: ctx, initialNodes: nodes)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
    }

    func testMosaicoRosterBlockViewMountsNativeControlsAndOfflineState() {
        let ctx = MockMosaicoHostContext()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: []
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterBlockView(noteLogicalPath: "/projects/spiti", context: ctx, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
        XCTAssertFalse(collectSubviews(in: c1.view).isEmpty)
    }

    func testMosaicoUIPluginOmitsRedundantOpenPathCommands() {
        let ctx = MockMosaicoHostContext()
        let plugin = MosaicoUIPlugin(processState: .init())
        let commands = plugin.launcherCommands(context: ctx)
        XCTAssertFalse(commands.contains { $0.id == "open-channels" || $0.id == "open-sessions" })
        XCTAssertTrue(commands.contains { $0.id == "refresh-roster" })
    }

    func testMountMosaicoViewRejectsMissingOrExistingPathAndOpensSheetForNewPath() async throws {
        let ctx = MockMosaicoHostContext()
        ctx.canonicalMountPaths = [
            "/projects/spiti/mosaico": "/projects/spiti/mosaico",
            "agents": "/projects/spiti/agents"
        ]
        let plugin = MosaicoUIPlugin(processState: .init())
        let mountCmd = try XCTUnwrap(plugin.launcherCommands(context: ctx).first { $0.id == "mount-view" })
        XCTAssertTrue(mountCmd.parameters.first(where: { $0.id == "path" })?.acceptsFreeformPath == true)
        XCTAssertTrue(mountCmd.requiresInteractiveUI)
        XCTAssertTrue(mountCmd.supportsPipelineExecution)
        XCTAssertEqual(mountCmd.outputFields.map(\.id), ["path", "uri"])

        // Invoked without a path -> does not present sheet
        do {
            _ = try await mountCmd.perform(PluginCommandInvocation())
            XCTFail("Expected a missing mount path to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "A mount path is required.")
        }
        XCTAssertEqual(ctx.presentedSheetCount, 0)

        // Invoked with an already-existing path -> does not present sheet
        do {
            _ = try await mountCmd.perform(PluginCommandInvocation(arguments: ["path": .string("/projects/spiti/mosaico")]))
            XCTFail("Expected an existing mount path to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "A workspace item already exists at /projects/spiti/mosaico.")
        }
        XCTAssertEqual(ctx.presentedSheetCount, 0)

        // Invoked with a non-existent path -> presents native mount editor sheet and cancels cleanly on dismiss
        ctx.autoDismissPresentedSheet = true
        do {
            _ = try await mountCmd.perform(PluginCommandInvocation(logicalPath: "/projects/spiti", arguments: ["path": .string("agents")]))
            XCTFail("Expected dismissing mount sheet without saving to report cancellation")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Mount cancelled.")
        }
        XCTAssertEqual(ctx.requestedMountScope, "/projects/spiti")
        XCTAssertEqual(ctx.presentedSheetCount, 1)
    }

    func testMosaicoURLRoutingResolvesChannelAndAgentPane() {
        let plugin = MosaicoUIPlugin(processState: .init())
        let url = URL(string: "mosaico://infrastructure/?agent=@delta-123-agy")!
        guard case .pane(let pane) = plugin.resolveURL(url) else {
            return XCTFail("Expected mosaico:// channel URL to resolve to a plugin pane")
        }
        XCTAssertEqual(pane.descriptor.pluginID, "mosaico")
        XCTAssertEqual(pane.descriptor.paneKind, MosaicoURLParser.channelPaneKind)
        XCTAssertEqual(pane.descriptor.title, "#infrastructure")
        let payload = pane.descriptor.decodePayload(MosaicoChannelPanePayload.self)
        XCTAssertEqual(payload, MosaicoChannelPanePayload(channel: "infrastructure", agent: "delta-123-agy"))

        let nested = URL(string: "mosaico://household/android/?agent=nova-988-agy")!
        guard case .pane(let nestedPane) = plugin.resolveURL(nested) else {
            return XCTFail("Expected canonical nested mosaico:// URL to resolve")
        }
        let nestedPayload = nestedPane.descriptor.decodePayload(MosaicoChannelPanePayload.self)
        XCTAssertEqual(nestedPayload, MosaicoChannelPanePayload(channel: "household/android", agent: "nova-988-agy"))

        let tripleSlash = URL(string: "mosaico:///household/android?agent=nova-988-agy")!
        XCTAssertEqual(plugin.resolveURL(tripleSlash), .invalid)

        XCTAssertEqual(plugin.resolveURL(URL(string: "https://example.com")!), .unhandled)

        // Verify shared plugin-local conformance fixture.
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SpitiMosaicoPluginTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // mosaico
            .appendingPathComponent("tests/uri-conformance.json")
        if let data = try? Data(contentsOf: fixtureURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for entry in (json["validCases"] as? [[String: Any]]) ?? [] {
                guard let uriStr = entry["canonicalUri"] as? String,
                      let uri = URL(string: uriStr),
                      let expectedChannel = entry["channel"] as? String else {
                    XCTFail("Malformed validCase in uri-conformance.json")
                    continue
                }
                let expectedAgent = entry["agent"] as? String
                let expectedRelay = entry["relay"] as? String
                XCTAssertEqual(
                    MosaicoURLParser.parseChannelURL(uri),
                    MosaicoChannelPanePayload(
                        channel: expectedChannel,
                        agent: expectedAgent,
                        relay: expectedRelay
                    ),
                    "Mismatch for \(uriStr)"
                )
            }
            for invalid in (json["invalidUris"] as? [String]) ?? [] {
                if let uri = URL(string: invalid) {
                    XCTAssertNil(MosaicoURLParser.parseChannelURL(uri), "Expected nil for \(invalid)")
                }
            }
        } else {
            XCTFail("Missing plugin-local fixture at \(fixtureURL.path)")
        }
    }

    func testMosaicoActionsSettingsAndEditorMountNativeControls() {
        let ctx = MockMosaicoHostContext()
        let settingsView = NavigationStack {
            MosaicoSettingsView(context: ctx)
        }
        let host1 = UIHostingController(rootView: settingsView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 600, height: 700))
        window.rootViewController = host1
        window.makeKeyAndVisible()
        host1.view.layoutIfNeeded()
        XCTAssertTrue(
            collectSubviews(in: host1.view).contains { $0 is UICollectionView || $0 is UITableView },
            "MosaicoSettingsView must mount native UICollectionView/UITableView Form"
        )

        let editorView = NavigationStack {
            MosaicoActionEditorView(
                action: MosaicoActionDefinition(
                    id: "expand",
                    title: "Expand",
                    prompt: "Read {path}\n{{#selection}}\n> {selection}\n{{/selection}}"
                ),
                existingIDs: [],
                context: ctx,
                onSave: { _ in }
            )
        }
        let host2 = UIHostingController(rootView: editorView)
        window.rootViewController = host2
        host2.view.layoutIfNeeded()
        XCTAssertTrue(
            collectSubviews(in: host2.view).contains { $0 is UICollectionView || $0 is UITableView },
            "MosaicoActionEditorView must mount native UICollectionView/UITableView Form"
        )
        XCTAssertTrue(
            collectSubviews(in: host2.view).contains { $0 is UITextField },
            "MosaicoActionEditorView must mount native UITextField"
        )
        XCTAssertTrue(
            collectSubviews(in: host2.view).contains { $0 is UITextView },
            "MosaicoActionEditorView must mount native UITextView for prompt editor"
        )
        window.isHidden = true
    }

    func testMosaicoMountEditorViewMountsNativeForm() {
        let ctx = MockMosaicoHostContext()
        let (window, controller) = hostInWindow(
            NavigationStack {
                MosaicoMountEditorView(
                    binding: nil,
                    suggestedMountPath: "/projects/spiti/agents",
                    context: ctx,
                    onSave: { _ in },
                    onCancel: {}
                )
            }
        )
        defer { window.isHidden = true }
        let views = collectSubviews(in: controller.view)
        XCTAssertTrue(views.contains { $0 is UIScrollView })
        XCTAssertTrue(views.contains { $0 is UITextView || $0 is UITextField })
    }

    func testPermanentAgentIdentitiesAddSingleAndAddAllIdempotently() throws {
        let ctx = MockMosaicoHostContext()
        let devPi = MosaicoPermanentAgent(
            slug: "dev-pi",
            harness: "pi",
            sourceKind: "native_profile",
            description: "Native agent profile"
        )
        let agy = MosaicoPermanentAgent(
            slug: "agy",
            harness: "agy",
            sourceKind: "generic",
            description: "Generic AGY agent"
        )
        XCTAssertEqual(devPi.stableIdentityKey, "mosaico:agent:dev-pi")
        XCTAssertEqual(devPi.identityDetail, "Mosaico · pi")
        XCTAssertEqual(devPi.displayDescription, "Native agent profile")

        let added = try MosaicoAgentIdentityActions.addIdentity(for: devPi, context: ctx)
        XCTAssertEqual(added.name, "dev-pi")
        XCTAssertNotNil(MosaicoAgentIdentityActions.matchingMember(for: devPi, in: ctx.groupMembers))
        XCTAssertNil(MosaicoAgentIdentityActions.matchingMember(for: agy, in: ctx.groupMembers))

        // Add all adds only missing agents (agy) without duplicating dev-pi.
        let batch = try MosaicoAgentIdentityActions.addAllMissingIdentities(for: [devPi, agy], context: ctx)
        XCTAssertEqual(batch.map(\.name), ["agy"])
        XCTAssertEqual(ctx.groupMembers.count, 2)

        // Agent Identities lives inside Settings → Mosaico (not as a separate launcher command).
        let plugin = MosaicoUIPlugin(processState: .init())
        XCTAssertNil(plugin.launcherCommands(context: ctx).first { $0.id == "mosaico.manage-agent-identities" })

        // Pushed Settings view mounts native List.
        let (window, controller) = hostInWindow(
            MosaicoAgentIdentitiesView(
                mountLogicalPath: "/projects/spiti/mosaico",
                context: ctx,
                initialAgents: [devPi, agy]
            )
        )
        defer { window.isHidden = true }
        XCTAssertTrue(collectSubviews(in: controller.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testAppSettingsEntryMountsNativeMosaicoFormAndSyncsLocalConfig() throws {
        let ctx = MockMosaicoHostContext()
        let plugin = MosaicoUIPlugin(processState: .init())
        let entry = try XCTUnwrap(plugin.appSettingsEntry(context: ctx))
        XCTAssertEqual(entry.id, "mosaico")
        XCTAssertEqual(entry.title, "Mosaico")

        let suiteName = "spiti-mosaico-settings-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ctx.localStore = SpitiLocalStore(defaults: defaults, secrets: InMemorySecretStorage())
        ctx.localStore.set("wss://nip29.f7z.io", forKey: SpitiLocalStore.Keys.nostrRelay)
        let store = MosaicoLocalSettingsStore()
        try store.syncToRust(context: ctx)
        XCTAssertTrue(ctx.localConfigByPlugin["mosaico"]?.contains("wss://nip29.f7z.io") == true)

        let (window, controller) = hostInWindow(MosaicoSettingsView(context: ctx, settings: store))
        defer { window.isHidden = true }
        XCTAssertTrue(collectSubviews(in: controller.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testRelayCatalogPickerHelpersAndNativeListMount() {
        XCTAssertEqual(MosaicoMountEditorView.selectionSummary([], emptyLabel: "All"), "All")
        XCTAssertEqual(MosaicoMountEditorView.selectionSummary(["household"], emptyLabel: "All"), "household")
        XCTAssertEqual(
            MosaicoMountEditorView.selectionSummary(["household", "mosaico"], emptyLabel: "All"),
            "household, mosaico"
        )
        XCTAssertEqual(
            MosaicoMountEditorView.selectionSummary(["household", "mosaico", "fava2"], emptyLabel: "All"),
            "3 selected"
        )

        let (window, controller) = hostInWindow(
            NavigationStack {
                MosaicoCatalogPickerView(
                    title: "Include Workspaces",
                    emptyHint: "Leave unselected to include all.",
                    items: [
                        MosaicoPickerItem(id: "household", value: "household", selected: true),
                        MosaicoPickerItem(id: "mosaico", value: "#Mosaico", selected: false),
                    ],
                    isLoading: false,
                    loadError: nil,
                    onEdit: { _ in },
                    onRefresh: {}
                )
            }
        )
        defer { window.isHidden = true }
        XCTAssertTrue(collectSubviews(in: controller.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    @MainActor
    func testMountFilterClientUsesProviderIdentityAndSendsFilteredChoices() async throws {
        let context = MockMosaicoHostContext()
        context.queryHandler = { pluginID, queryID, params in
            XCTAssertEqual(pluginID, "mosaico")
            XCTAssertEqual(queryID, "mount_filters")
            let request = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any]
            )
            let edit = try XCTUnwrap(request["edit"] as? [String: String])
            XCTAssertEqual(edit["filter"], "exclude_channels")
            XCTAssertEqual(edit["value"], "#HOUSEHOLD/android")
            XCTAssertEqual((request["filters"] as? [String: [String]])?["include_workspaces"], ["Household"])
            return Data(
                #"{"selections":{"include_workspaces":["Household"],"exclude_channels":[]},"rows":{"include_workspaces":[{"id":"household","value":"Household","description":"","selected":true,"available":false}]}}"#.utf8
            )
        }
        let response = try await MosaicoMountStore.loadFilters(
            filters: MosaicoMountFilters(includeWorkspaces: ["Household"]),
            catalog: MosaicoCatalog(),
            edit: MosaicoMountFilterEdit(filter: .excludeChannels, value: "#HOUSEHOLD/android"),
            context: context
        )
        let row = try XCTUnwrap(response.rows["include_workspaces"]?.first)
        XCTAssertEqual(row.id, "household")
        XCTAssertTrue(row.selected)
        XCTAssertFalse(row.available)
        XCTAssertEqual(response.selections.excludeChannels, [])
    }

    func testExistingMountForwardsOriginalBindingAndTypedDraftToHost() async throws {
        struct FutureOptions: Encodable {
            let workspace: String?
            let view: String?
            let include_stopped_sessions: Bool?
            let future: Int
        }
        let context = MockMosaicoHostContext()
        context.activeGroupID = "synthetic-group-b"
        let original = PluginMountBinding(
            id: "agent-list", pluginID: "mosaico", mountPath: nil, pattern: "/projects/*/agents",
            options: FutureOptions(workspace: "Alpha", view: nil, include_stopped_sessions: nil, future: 1),
            sourceToken: "source-a"
        )
        let saved = PluginMountBinding(
            id: original.id, pluginID: original.pluginID, mountPath: nil, pattern: original.pattern,
            options: FutureOptions(workspace: nil, view: "sessions", include_stopped_sessions: true, future: 2),
            sourceToken: original.sourceToken
        )
        context.saveMountHandler = { groupID, pluginID, binding, path, edits in
            XCTAssertEqual(groupID, "synthetic-group-a")
            XCTAssertEqual(pluginID, "mosaico")
            XCTAssertEqual(binding, original)
            XCTAssertNil(path)
            let draft = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(edits.utf8)) as? [String: Any])
            XCTAssertEqual(draft["view"] as? String, "sessions")
            XCTAssertEqual(draft["include_stopped_sessions"] as? Bool, true)
            let selections = try XCTUnwrap(draft["selections"] as? [String: [String]])
            XCTAssertEqual(selections["include_workspaces"], [])
            return saved
        }

        let result = try await MosaicoMountStore.saveMount(
            context: context,
            original: original,
            newPath: "/ignored",
            draft: MosaicoMountDraft(
                view: .sessions, includeStoppedSessions: true, selections: MosaicoMountFilterSelections()
            ),
            expectedGroupID: "synthetic-group-a"
        )

        XCTAssertEqual(result, saved)
    }

    func testNewMountForwardsRawPathAndReturnsHostAllocatedBinding() async throws {
        let context = MockMosaicoHostContext()
        let rawPath = " /projects/agents/ "
        let saved = PluginMountBinding(id: "allocated-by-host", pluginID: "mosaico", mountPath: "/projects/agents")
        context.saveMountHandler = { _, _, original, path, _ in
            XCTAssertNil(original)
            XCTAssertEqual(path, rawPath)
            return saved
        }

        let result = try await MosaicoMountStore.saveMount(
            context: context,
            original: nil,
            newPath: rawPath,
            draft: MosaicoMountDraft(view: .all, includeStoppedSessions: false, selections: MosaicoMountFilterSelections()),
            expectedGroupID: context.activeGroupID
        )

        XCTAssertEqual(result, saved)
    }

    func testMosaicoQuestionModelsDecodeWithAndWithoutQuestions() throws {
        // Plain message fixture without questions/answer decodes cleanly with defaults.
        let plainJSON = #"{"id":"m1","from":"quill-964-agy","recipients":[],"body":"hello","created_at":100}"#
        let plain = try JSONDecoder().decode(MosaicoMessage.self, from: Data(plainJSON.utf8))
        XCTAssertTrue(plain.questions.isEmpty)
        XCTAssertNil(plain.answer)
        XCTAssertFalse(plain.hasUnansweredQuestions)

        // Structured question + winning answer JSON matches Rust nip29-questions wire format.
        let structuredJSON = """
        {
          "id": "q1",
          "from": "quill-964-agy",
          "recipients": [],
          "body": "Ship it?",
          "created_at": 101,
          "questions": [
            {
              "id": "deploy",
              "kind": "single_choice",
              "short_title": "Deploy",
              "title": "Ship to TestFlight?",
              "description": "Build 42 passed.",
              "options": [
                { "id": "yes", "title": "Ship now", "description": "Upload immediately" },
                { "id": "no", "title": "Hold" }
              ]
            }
          ],
          "answer": {
            "event_id": "a1",
            "author": "pablo",
            "created_at": 105,
            "answers": [
              { "question_id": "deploy", "values": ["yes"] }
            ]
          }
        }
        """
        let msg = try JSONDecoder().decode(MosaicoMessage.self, from: Data(structuredJSON.utf8))
        XCTAssertEqual(msg.questions.count, 1)
        XCTAssertEqual(msg.questions[0].kind, .singleChoice)
        XCTAssertEqual(msg.questions[0].displayShortTitle, "Deploy")
        XCTAssertEqual(msg.questions[0].options.count, 2)
        XCTAssertEqual(msg.answer?.author, "pablo")
        XCTAssertEqual(msg.answer?.answers.first?.values, ["yes"])
        XCTAssertFalse(msg.hasUnansweredQuestions)
    }

    func testMosaicoQuestionCardViewMountsNativeControlsAcrossModes() {
        let singleQuestion = MosaicoQuestion(
            id: "deploy",
            kind: .singleChoice,
            shortTitle: "Deploy",
            title: "Ship to TestFlight?",
            description: "Build 42 is ready.",
            options: [
                MosaicoQuestionOption(id: "yes", title: "Ship now", description: "Upload to TestFlight"),
                MosaicoQuestionOption(id: "no", title: "Hold"),
            ]
        )

        // 1. 1-click single-choice renders native UIButtons.
        let (w1, c1) = hostInWindow(
            MosaicoQuestionCardView(
                questionEventID: "ev1",
                questions: [singleQuestion],
                answer: nil,
                onAnswer: { _, _ in nil }
            )
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertFalse(v1.isEmpty)
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
        XCTAssertGreaterThan(c1.sizeThatFits(in: CGSize(width: 400, height: 600)).height, 0)

        // 2. Multi-question form renders native UISegmentedControl + Submit button.
        let multiQuestion = MosaicoQuestion(
            id: "targets",
            kind: .multipleChoice,
            shortTitle: "Targets",
            title: "Which targets?",
            options: [
                MosaicoQuestionOption(id: "mac", title: "Mac"),
                MosaicoQuestionOption(id: "ios", title: "iPhone"),
            ]
        )
        let (w2, c2) = hostInWindow(
            MosaicoQuestionCardView(
                questionEventID: "ev2",
                questions: [singleQuestion, multiQuestion],
                answer: nil,
                onAnswer: { _, _ in nil }
            )
        )
        defer { w2.isHidden = true }
        let v2 = collectSubviews(in: c2.view)
        XCTAssertTrue(v2.contains { $0 is UISegmentedControl })
        XCTAssertGreaterThan(c2.sizeThatFits(in: CGSize(width: 400, height: 600)).height, 0)

        // 3. Freeform question renders native text input + Submit button.
        let freeformQuestion = MosaicoQuestion(
            id: "notes",
            kind: .freeform,
            shortTitle: "Notes",
            title: "Release notes?"
        )
        let (w3, c3) = hostInWindow(
            MosaicoQuestionCardView(
                questionEventID: "ev3",
                questions: [freeformQuestion],
                answer: nil,
                onAnswer: { _, _ in nil }
            )
        )
        defer { w3.isHidden = true }
        let v3 = collectSubviews(in: c3.view)
        XCTAssertTrue(v3.contains { $0 is UITextView || $0 is UITextField })
        XCTAssertGreaterThan(c3.sizeThatFits(in: CGSize(width: 400, height: 600)).height, 0)

        // 4. Answered state renders cleanly without interactive form buttons.
        let answered = MosaicoAnswerSummary(
            eventId: "ans1",
            author: "pablo",
            createdAt: 120,
            answers: [MosaicoQuestionAnswer(questionId: "deploy", values: ["yes"])]
        )
        let (w4, c4) = hostInWindow(
            MosaicoQuestionCardView(
                questionEventID: "ev1",
                questions: [singleQuestion],
                answer: answered,
                onAnswer: { _, _ in nil }
            )
        )
        defer { w4.isHidden = true }
        let v4 = collectSubviews(in: c4.view)
        XCTAssertFalse(v4.isEmpty)
        XCTAssertFalse(v4.contains { $0 is UISegmentedControl })
    }

    func testMosaicoSessionDetailViewRendersExactlyOneInteractiveCardForUnansweredMultiQuestion() {
        let q1 = MosaicoQuestion(
            id: "deploy",
            kind: .singleChoice,
            shortTitle: "Deploy",
            title: "Ship to TestFlight?",
            options: [
                MosaicoQuestionOption(id: "yes", title: "Ship now"),
                MosaicoQuestionOption(id: "no", title: "Hold"),
            ]
        )
        let q2 = MosaicoQuestion(
            id: "targets",
            kind: .multipleChoice,
            shortTitle: "Targets",
            title: "Which targets?",
            options: [
                MosaicoQuestionOption(id: "mac", title: "Mac"),
                MosaicoQuestionOption(id: "ios", title: "iPhone"),
            ]
        )
        let session = MosaicoSessionPayload(
            handle: "quill-964-agy",
            agent: "agy",
            state: "working",
            title: "Release",
            channels: ["#household"],
            messages: [
                MosaicoMessage(
                    id: "multi-q-1",
                    from: "quill-964-agy",
                    recipients: [],
                    body: "Confirm release options",
                    createdAt: 100,
                    questions: [q1, q2],
                    answer: nil
                )
            ]
        )
        let (window, controller) = hostInWindow(
            MosaicoSessionDetailView(
                session: session,
                onSend: { _, _ in nil },
                onAnswer: { _, _ in nil }
            )
        )
        defer { window.isHidden = true }
        let segmentedControls = collectSubviews(in: controller.view).filter { $0 is UISegmentedControl }
        XCTAssertEqual(segmentedControls.count, 1)
    }

    func testMarkdownParserHandlesBlocksAndFencedCode() {
        let source = """
        ## Findings

        Checked `mosaico-injections` in #digdig:
        - First **bold** item
        - Second item with [link](https://example.com)

        1. Step one
        2. Step two

        > Quoted note

        ```rust
        fn main() {
            println!("hi");
        }
        ```

        ---

        Done.
        """
        let blocks = MosaicoMarkdownParser.parse(source)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "Findings"),
            .paragraph("Checked `mosaico-injections` in #digdig:"),
            .bulletItem("First **bold** item"),
            .bulletItem("Second item with [link](https://example.com)"),
            .numberedItem(number: "1.", text: "Step one"),
            .numberedItem(number: "2.", text: "Step two"),
            .blockquote("Quoted note"),
            .codeBlock(language: "rust", code: "fn main() {\n    println!(\"hi\");\n}"),
            .divider,
            .paragraph("Done."),
        ])
    }

    func testMarkdownInlineStylesCodeAndMentions() {
        let attributed = MosaicoMarkdownInline.attributedString(
            from: "@ridge-explorer-pi checked `mosaico-injections` in #digdig",
            isOnTint: false
        )
        let plain = String(attributed.characters)
        XCTAssertTrue(plain.contains("mosaico-injections"))
        XCTAssertFalse(plain.contains("`"))

        let hasCodeBackground = attributed.runs.contains { run in
            run.inlinePresentationIntent?.contains(.code) == true && run.backgroundColor != nil
        }
        XCTAssertTrue(hasCodeBackground)
    }

    func testChatGroupingAndSenderInitials() {
        let m1 = MosaicoMessage(id: "1", from: "ridge-explorer-pi", recipients: [], body: "First", createdAt: 1_700_000_000)
        let m2 = MosaicoMessage(id: "2", from: "ridge-explorer-pi", recipients: [], body: "Second", createdAt: 1_700_000_060)
        let m3 = MosaicoMessage(id: "3", from: "Pablo", isSelf: true, recipients: [], body: "Reply", createdAt: 1_700_000_120)
        let entries = MosaicoChatEntry.buildEntries(from: [m1, m2, m3])

        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries[0].showDaySeparator)
        XCTAssertFalse(entries[0].isGroupedWithPrevious)
        XCTAssertTrue(entries[0].isGroupedWithNext)

        XCTAssertFalse(entries[1].showDaySeparator)
        XCTAssertTrue(entries[1].isGroupedWithPrevious)
        XCTAssertFalse(entries[1].isGroupedWithNext)

        XCTAssertFalse(entries[2].isGroupedWithPrevious)
        XCTAssertFalse(entries[2].isGroupedWithNext)

        XCTAssertEqual(MosaicoSenderStyle.initials(for: "ridge-explorer-pi"), "RE")
        XCTAssertEqual(MosaicoSenderStyle.initials(for: "Pablo"), "PA")
    }

    func testMessageDecodesIsSelfFlag() throws {
        let json = """
        {"id":"e1","from":"Pablo","is_self":true,"recipients":[],"body":"Hi","created_at":123}
        """
        let decoded = try JSONDecoder().decode(MosaicoMessage.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.isSelf)

        let otherJSON = """
        {"id":"e2","from":"ridge-explorer-pi","recipients":[],"body":"Hi","created_at":124}
        """
        let otherDecoded = try JSONDecoder().decode(MosaicoMessage.self, from: Data(otherJSON.utf8))
        XCTAssertFalse(otherDecoded.isSelf)
    }

    @MainActor
    func testComputedPropertyDescriptorsAndSessionPropertiesDecoding() throws {
        let plugin = MosaicoUIPlugin(processState: .init())
        XCTAssertEqual(plugin.computedPropertyDescriptors.count, 1)
        XCTAssertEqual(plugin.computedPropertyDescriptors[0].key, "mosaico:unanswered-questions")
        XCTAssertEqual(plugin.computedPropertyDescriptors[0].label, "Unanswered Questions")
        XCTAssertEqual(plugin.computedPropertyDescriptors[0].kind, .boolean)

        let json = """
        {
          "revision": 7,
          "full_snapshot": true,
          "changed": {
            "flint-138-agy": {
              "unanswered_questions": true,
              "unanswered_count": 1,
              "complete": true
            },
            "ember-agy": {
              "unanswered_questions": false,
              "unanswered_count": 0,
              "complete": true
            },
            "offline-agent": {
              "unanswered_questions": null,
              "unanswered_count": 0,
              "complete": false
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(
            MosaicoSessionPropertiesDelta.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(decoded.revision, 7)
        XCTAssertTrue(decoded.fullSnapshot)
        XCTAssertEqual(decoded.changed["flint-138-agy"]?.unansweredQuestions, true)
        XCTAssertEqual(decoded.changed["ember-agy"]?.unansweredQuestions, false)
        XCTAssertNil(decoded.changed["offline-agent"]?.unansweredQuestions)
        XCTAssertEqual(decoded.changed["offline-agent"]?.complete, false)

        let mapped = MosaicoUIPlugin.metadataFieldsByLogicalPath(
            bindings: [
                ("/projects/spiti/work/a", "@flint-138-agy"),
                ("/projects/spiti/work/b", "ember-agy"),
                ("/projects/spiti/work/c", "offline-agent"),
            ],
            sessions: decoded.changed
        )
        XCTAssertEqual(mapped["/projects/spiti/work/a"]?.first?.value, "true")
        XCTAssertEqual(mapped["/projects/spiti/work/b"]?.first?.value, "false")
        XCTAssertNil(mapped["/projects/spiti/work/c"])
    }

    @MainActor
    func testRebindingAgentCancelsPreviousPushWaitAndRehydratesWithoutIdleWakeups() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let plugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let context = MockMosaicoHostContext()
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        let delta = MosaicoSessionPropertiesDelta(
            revision: 1,
            fullSnapshot: true,
            changed: [:]
        )
        let deltaData = try JSONEncoder().encode(delta)
        let firstWaitStarted = expectation(description: "first stream wait started")
        let secondWaitStarted = expectation(description: "replacement stream wait started")
        var waitCallCount = 0
        var activeWaitCount = 0
        var maximumActiveWaitCount = 0
        var queryCount = 0

        context.queryHandler = { _, queryID, _ in
            XCTAssertEqual(queryID, "session_properties_delta")
            queryCount += 1
            return deltaData
        }
        context.waitStreamHandler = { _, streamID, _ in
            XCTAssertEqual(streamID, "session_roster")
            waitCallCount += 1
            activeWaitCount += 1
            maximumActiveWaitCount = max(maximumActiveWaitCount, activeWaitCount)
            defer { activeWaitCount -= 1 }
            if waitCallCount == 1 {
                firstWaitStarted.fulfill()
            } else if waitCallCount == 2 {
                secondWaitStarted.fulfill()
            }
            try await Task.sleep(for: .seconds(30))
            return 2
        }

        let sink = PluginMetadataSink { _ in }
        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        await fulfillment(of: [firstWaitStarted], timeout: 2.0)

        // Quiet window: zero additional queries or wakeups while stream is idle.
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(queryCount, 1, "Quiet push stream must perform 0 idle polls")
        XCTAssertEqual(waitCallCount, 1, "Quiet push stream must stay parked on 1 stream wait")

        // Rebinding cancels the previous wait immediately and starts a fresh hydration + wait.
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/b", "ember-agy"),
        ]
        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        await fulfillment(of: [secondWaitStarted], timeout: 2.0)
        XCTAssertEqual(maximumActiveWaitCount, 1)

        plugin.onComputedMetadataLifecycleChanged(enabled: false, context: context, sink: sink)
    }

    @MainActor
    func testProcessStateSharesOnePushStreamAcrossPluginInstances() async throws {
        let processState = MosaicoUIPlugin.ProcessState()
        let firstPlugin = MosaicoUIPlugin(processState: processState)
        let secondPlugin = MosaicoUIPlugin(processState: processState)
        let firstContext = MockMosaicoHostContext()
        let secondContext = MockMosaicoHostContext()
        firstContext.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]
        secondContext.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let delta = MosaicoSessionPropertiesDelta(revision: 1, fullSnapshot: true, changed: [:])
        let deltaData = try JSONEncoder().encode(delta)
        let waitStarted = expectation(description: "shared stream wait started")
        var activeWaitCount = 0
        var maximumActiveWaitCount = 0
        var lastQueriedHandles: [String] = []
        var fulfilled = false

        let queryHandler: (String, String, String) async throws -> Data = { _, queryID, paramsJSON in
            XCTAssertEqual(queryID, "session_properties_delta")
            if let paramsData = paramsJSON.data(using: .utf8),
               let params = try? JSONSerialization.jsonObject(with: paramsData) as? [String: Any] {
                lastQueriedHandles = (params["handles"] as? [String]) ?? []
            }
            return deltaData
        }
        let waitHandler: (String, String, UInt64) async throws -> UInt64 = { _, _, _ in
            activeWaitCount += 1
            maximumActiveWaitCount = max(maximumActiveWaitCount, activeWaitCount)
            defer { activeWaitCount -= 1 }
            if !fulfilled, lastQueriedHandles == ["ember-agy", "flint-138-agy"] {
                fulfilled = true
                waitStarted.fulfill()
            }
            try await Task.sleep(for: .seconds(30))
            return 2
        }
        firstContext.queryHandler = queryHandler
        secondContext.queryHandler = queryHandler
        firstContext.waitStreamHandler = waitHandler
        secondContext.waitStreamHandler = waitHandler

        let sink = PluginMetadataSink { _ in }
        firstPlugin.onComputedMetadataLifecycleChanged(enabled: true, context: firstContext, sink: sink)
        secondPlugin.onComputedMetadataLifecycleChanged(enabled: true, context: secondContext, sink: sink)
        await fulfillment(of: [waitStarted], timeout: 2.0)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(
            maximumActiveWaitCount,
            1,
            "Metadata push stream must be single-flight across workspace-owned plugin instances"
        )
        XCTAssertEqual(lastQueriedHandles, ["ember-agy", "flint-138-agy"])

        firstPlugin.onComputedMetadataLifecycleChanged(enabled: false, context: firstContext, sink: sink)
        secondPlugin.onComputedMetadataLifecycleChanged(enabled: false, context: secondContext, sink: sink)
    }

    @MainActor
    func testRebindingAgentClearsStaleMetadataImmediatelyBeforeAsyncQuery() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let plugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let context = MockMosaicoHostContext()
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let initialDelta = MosaicoSessionPropertiesDelta(
            revision: 1,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: true,
                    unansweredCount: 1,
                    complete: true
                ),
                "ember-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: false,
                    unansweredCount: 0,
                    complete: true
                ),
            ]
        )
        let initialData = try JSONEncoder().encode(initialDelta)
        var failSubsequentQueries = false
        let initialApplied = expectation(description: "initial delta applied")

        context.queryHandler = { _, queryID, _ in
            if failSubsequentQueries {
                throw NSError(domain: "test", code: 1)
            }
            XCTAssertEqual(queryID, "session_properties_delta")
            return initialData
        }

        var publishedHistory: [[String: [PluginNoteMetadataField]]] = []
        let sink = PluginMetadataSink { byPath in
            publishedHistory.append(byPath)
            if byPath["/projects/spiti/work/a"]?.first?.value == "true" {
                initialApplied.fulfill()
            }
        }

        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        await fulfillment(of: [initialApplied], timeout: 2.0)

        failSubsequentQueries = true
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "new-agent-agy"),
            ("/projects/spiti/work/b", "ember-agy"),
        ]
        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)

        let latest = try XCTUnwrap(publishedHistory.last)
        XCTAssertNil(latest["/projects/spiti/work/a"], "Rebound note must immediately drop stale computed metadata")
        XCTAssertEqual(latest["/projects/spiti/work/b"]?.first?.value, "false")

        plugin.onComputedMetadataLifecycleChanged(enabled: false, context: context, sink: sink)
    }

    @MainActor
    func testIncrementalDeltaMergesChangedHandleWithoutDroppingUnchangedHandles() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let plugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let context = MockMosaicoHostContext()
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let initialDelta = MosaicoSessionPropertiesDelta(
            revision: 1,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: false,
                    unansweredCount: 0,
                    complete: true
                ),
                "ember-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: false,
                    unansweredCount: 0,
                    complete: true
                ),
            ]
        )
        let incrementalDelta = MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: false,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: true,
                    unansweredCount: 1,
                    complete: true
                ),
            ]
        )

        var queryCall = 0
        var waitCall = 0
        let updatedApplied = expectation(description: "incremental delta applied")
        context.queryHandler = { _, queryID, _ in
            XCTAssertEqual(queryID, "session_properties_delta")
            queryCall += 1
            return try JSONEncoder().encode(queryCall == 1 ? initialDelta : incrementalDelta)
        }
        context.waitStreamHandler = { _, _, afterRev in
            waitCall += 1
            if waitCall == 1 {
                XCTAssertEqual(afterRev, 1)
                return 2
            }
            try await Task.sleep(for: .seconds(30))
            return 3
        }

        var latestPublished: [String: [PluginNoteMetadataField]] = [:]
        let sink = PluginMetadataSink { fields in
            latestPublished = fields
            if fields["/projects/spiti/work/a"]?.first?.value == "true" {
                updatedApplied.fulfill()
            }
        }

        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        await fulfillment(of: [updatedApplied], timeout: 2.0)

        XCTAssertEqual(latestPublished["/projects/spiti/work/a"]?.first?.value, "true")
        XCTAssertEqual(latestPublished["/projects/spiti/work/b"]?.first?.value, "false")

        plugin.onComputedMetadataLifecycleChanged(enabled: false, context: context, sink: sink)
    }

    @MainActor
    func testFailedWorkspaceQueryContextFallsBackToAnotherRegistration() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let failingPlugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let healthyPlugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let failingContext = MockMosaicoHostContext()
        let healthyContext = MockMosaicoHostContext()
        failingContext.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]
        healthyContext.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        failingContext.queryHandler = { _, _, _ in
            throw NSError(domain: "detached-workspace", code: 1)
        }
        let healthyDelta = MosaicoSessionPropertiesDelta(
            revision: 3,
            fullSnapshot: true,
            changed: [
                "ember-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: true,
                    unansweredCount: 1,
                    complete: true
                ),
            ]
        )
        var healthyQueryCount = 0
        healthyContext.queryHandler = { _, queryID, _ in
            XCTAssertEqual(queryID, "session_properties_delta")
            healthyQueryCount += 1
            return try JSONEncoder().encode(healthyDelta)
        }

        let failingSink = PluginMetadataSink { _ in }
        var healthyPublished: [String: [PluginNoteMetadataField]] = [:]
        let healthySink = PluginMetadataSink { fields in
            healthyPublished = fields
        }
        failingPlugin.onComputedMetadataLifecycleChanged(
            enabled: true,
            context: failingContext,
            sink: failingSink
        )
        healthyPlugin.onComputedMetadataLifecycleChanged(
            enabled: true,
            context: healthyContext,
            sink: healthySink
        )
        try await Task.sleep(for: .milliseconds(100))

        failingPlugin.onComputedMetadataLifecycleChanged(enabled: false, context: failingContext, sink: failingSink)
        healthyPlugin.onComputedMetadataLifecycleChanged(enabled: false, context: healthyContext, sink: healthySink)

        XCTAssertGreaterThanOrEqual(
            healthyQueryCount,
            1,
            "A failed selected workspace context must not starve healthy registered contexts"
        )
        XCTAssertEqual(healthyPublished["/projects/spiti/work/b"]?.first?.value, "true")
    }

    @MainActor
    func testMalformedInitialSessionPropertiesResponseDoesNotSpin() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let plugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let context = MockMosaicoHostContext()
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        var initialQueryCount = 0
        context.queryHandler = { _, queryID, _ in
            XCTAssertEqual(queryID, "session_properties_delta")
            initialQueryCount += 1
            await Task.yield()
            return Data("not-json".utf8)
        }
        context.waitStreamHandler = { _, _, _ in
            XCTFail("Malformed initial data must not fall through to a stream wait")
            return 1
        }

        let sink = PluginMetadataSink { _ in }
        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        try await Task.sleep(for: .milliseconds(100))
        plugin.onComputedMetadataLifecycleChanged(enabled: false, context: context, sink: sink)

        XCTAssertLessThanOrEqual(
            initialQueryCount,
            2,
            "A malformed response must back off instead of immediately re-querying in a tight loop"
        )
    }

    @MainActor
    func testInterrogate_InitialSnapshotTransientErrorKillsFeedPermanently() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let plugin = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let context = MockMosaicoHostContext()
        context.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        let healthyDelta = MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: true,
                    unansweredCount: 1,
                    complete: true
                ),
            ]
        )
        let healthyData = try JSONEncoder().encode(healthyDelta)

        var queryCount = 0
        context.queryHandler = { _, queryID, _ in
            XCTAssertEqual(queryID, "session_properties_delta")
            queryCount += 1
            if queryCount == 1 {
                throw NSError(domain: "relay-offline-at-launch", code: 1)
            }
            return healthyData
        }

        var latestPublished: [String: [PluginNoteMetadataField]] = [:]
        let sink = PluginMetadataSink { fields in
            latestPublished = fields
        }

        plugin.onComputedMetadataLifecycleChanged(enabled: true, context: context, sink: sink)
        // Wait past the 5-second backoff in startSnapshotIfNeeded()
        try await Task.sleep(for: .milliseconds(5500))
        plugin.onComputedMetadataLifecycleChanged(enabled: false, context: context, sink: sink)

        XCTAssertGreaterThanOrEqual(
            queryCount,
            2,
            "After a transient initial snapshot failure and 5s backoff, feed must retry hydration instead of dying permanently"
        )
        XCTAssertEqual(
            latestPublished["/projects/spiti/work/a"]?.first?.value,
            "true",
            "Live Mosaico properties must publish once transient initial query error clears"
        )
    }

    @MainActor
    func testInterrogate_RemoveAndReupdateWhileSnapshotInFlightSpawnsDuplicateConcurrentSnapshots() async throws {
        let feed = MosaicoSessionPropertiesFeed(querySource: MosaicoSessionPropertiesQuerySource())
        let pluginA = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let pluginB = MosaicoUIPlugin(sessionPropertiesFeed: feed)
        let ctxA = MockMosaicoHostContext()
        let ctxB = MockMosaicoHostContext()
        ctxA.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]
        ctxB.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let deltaA = try JSONEncoder().encode(MosaicoSessionPropertiesDelta(revision: 1, fullSnapshot: true, changed: [:]))
        let deltaB = try JSONEncoder().encode(MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: true,
            changed: [
                "ember-agy": MosaicoSessionPropertyState(
                    unansweredQuestions: true,
                    unansweredCount: 1,
                    complete: true
                ),
            ]
        ))

        var firstQueryContinuation: CheckedContinuation<Data, Error>?
        var gen3Continuations: [CheckedContinuation<Data, Error>] = []
        let firstQueryStarted = expectation(description: "first query started")
        let secondQueryStarted = expectation(description: "gen3 query started")
        var gen3QueryCount = 0
        var activeGen3Queries = 0
        var maxConcurrentGen3Queries = 0

        ctxA.queryHandler = { _, _, _ in
            // Simulates non-cancellable Rust FFI via PluginProviderFFI.call returning normally even if Swift Task was cancelled
            try await withCheckedThrowingContinuation { cont in
                firstQueryContinuation = cont
                firstQueryStarted.fulfill()
            }
        }
        ctxB.queryHandler = { _, _, _ in
            gen3QueryCount += 1
            activeGen3Queries += 1
            maxConcurrentGen3Queries = max(maxConcurrentGen3Queries, activeGen3Queries)
            defer { activeGen3Queries -= 1 }
            if gen3QueryCount == 1 {
                secondQueryStarted.fulfill()
            }
            return try await withCheckedThrowingContinuation { cont in
                gen3Continuations.append(cont)
            }
        }

        let sink = PluginMetadataSink { _ in }
        pluginA.onComputedMetadataLifecycleChanged(enabled: true, context: ctxA, sink: sink)
        await fulfillment(of: [firstQueryStarted], timeout: 2.0)

        // Remove last binding -> remove(id) cancels task #1 and clears self.snapshotTask = nil
        pluginA.onComputedMetadataLifecycleChanged(enabled: false, context: ctxA, sink: sink)
        // Immediately register pluginB -> starts task #2 for gen 3
        pluginB.onComputedMetadataLifecycleChanged(enabled: true, context: ctxB, sink: sink)
        await fulfillment(of: [secondQueryStarted], timeout: 2.0)

        // Task #1's non-cancellable FFI call finishes normally
        firstQueryContinuation?.resume(returning: deltaA)
        try await Task.sleep(for: .milliseconds(80))

        // Unblock all gen 3 continuations so test tears down cleanly
        let toResume = gen3Continuations
        gen3Continuations.removeAll()
        for cont in toResume {
            cont.resume(returning: deltaB)
        }
        try await Task.sleep(for: .milliseconds(50))
        pluginB.onComputedMetadataLifecycleChanged(enabled: false, context: ctxB, sink: sink)

        XCTAssertEqual(
            maxConcurrentGen3Queries,
            1,
            "Cancelled stale snapshotTask must not clobber active snapshotTask and spawn duplicate concurrent snapshot queries"
        )
        XCTAssertEqual(
            gen3QueryCount,
            1,
            "Single-flight snapshot hydration must run only 1 query for generation 3"
        )
    }
}
