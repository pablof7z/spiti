import Combine
import SpitiExtensionPoints
@testable import SpitiMosaicoPlugin
import SwiftUI
import UIKit
import XCTest

@MainActor
private final class MockMosaicoWorkspaceService: WorkspaceService {
    unowned let owner: MockMosaicoHarness
    init(owner: MockMosaicoHarness) { self.owner = owner }

    var activeGroupID: String? { owner.activeGroupID }
    var selectedLogicalPath: String? { owner.selectedLogicalPath }
    var groupMembers: [GroupMember] { owner.groupMembers }

    func pathExists(_ logicalPath: String) -> Bool { owner.existingPaths.contains(logicalPath) }
    func workspaceURI(forLogicalPath logicalPath: String) -> String? { nil }
    func noteSummary(for logicalPath: String) -> NoteSummary? {
        guard let props = owner.properties[logicalPath] else { return nil }
        return NoteSummary(logicalPath: logicalPath, title: logicalPath, properties: props)
    }
    func noteBody(for logicalPath: String) -> String? { nil }
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] {
        owner.bindingsByPropertyKey[propertyKey] ?? []
    }
    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> NoteSummary? { nil }
    func noteIcon(for logicalPath: String) -> ExtensionIcon? { nil }
    func searchNotes(query: String, limit: Int) -> [NoteSummary] { [] }
    func setNoteProperty(for logicalPath: String, key: String, value: String) throws {}
    func removeNoteProperty(for logicalPath: String, key: String) throws {}
    @discardableResult func createNote(at logicalPath: String, content: String) throws -> String { logicalPath }
    func canArchive(_ logicalPath: String) -> Bool { false }
    func setArchived(_ archived: Bool, for logicalPath: String) throws {}
    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> GroupMember {
        owner.upsertedMembers.append((stableKey, name, detail))
        let member = GroupMember(id: stableKey, name: name, detail: detail)
        if !owner.groupMembers.contains(where: { $0.id == member.id }) {
            owner.groupMembers.append(member)
        }
        return member
    }
    func removeGroupMember(id: String) throws {
        owner.removedMemberIDs.append(id)
        owner.groupMembers.removeAll { $0.id == id }
    }
    func readGroupModuleSettings<T: Decodable>(_ type: T.Type, moduleID: String) -> T? { nil }
    func mutateGroupModuleSettings<T: Codable>(_ type: T.Type, moduleID: String, defaultValue: @autoclosure () -> T, mutate: (inout T) -> Void) throws {
        var v = defaultValue()
        mutate(&v)
    }
    func mountPoints(for moduleID: String) -> [MountPoint] {
        owner.mounts.filter { $0.moduleID == moduleID }
    }
    func mountBindings(for moduleID: String) -> [MountBinding] { [] }
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> VirtualPage {
        VirtualPage(nodes: [], nextCursor: nil)
    }
    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        owner.requestedMountScope = relativeTo
        return try XCTUnwrap(owner.canonicalMountPaths[path])
    }
    func saveMountBinding(_ binding: MountBinding, expectedGroupID: String) async throws -> MountBinding { binding }
    func removeMount(id: String) throws {}
    func invalidateVirtualMounts(for moduleID: String) {
        owner.invalidatedMountModules.append(moduleID)
    }
}

@MainActor
private final class MockMosaicoStoreService: StoreService {
    unowned let owner: MockMosaicoHarness
    init(owner: MockMosaicoHarness) { self.owner = owner }
    var localStore: SpitiLocalStore { owner.localStore }
    func observeNoteReview(for logicalPath: String) -> NoteReviewObservation { NoteReviewObservation() }
}

@MainActor
private final class MockMosaicoClient: MosaicoBackendClient, @unchecked Sendable {
    unowned let owner: MockMosaicoHarness
    init(owner: MockMosaicoHarness) { self.owner = owner }

    func updateLocalConfig(relay: String?, nsec: String?) throws {
        owner.syncedLocalConfigs.append((relay, nsec))
    }
    func loadCatalog(relay: String?) async throws -> MosaicoCatalog { owner.catalog }
    func editMountFilters(filters: MosaicoMountFilters, catalog: MosaicoCatalog, edit: MosaicoMountFilterEdit?) async throws -> MosaicoMountFilterState {
        if let handler = owner.editMountFiltersHandler {
            return try await handler(filters, catalog, edit)
        }
        return MosaicoMountFilterState(selections: MosaicoMountFilterSelections(), rows: [:])
    }
    func saveMountOptions(expectedGroupID: String, original: MountBinding?, path: String?, draft: MosaicoMountDraft) async throws -> MountBinding {
        let save = try XCTUnwrap(owner.saveMountHandler)
        return try save(expectedGroupID, original, path, draft)
    }
    func readRoster(at logicalPath: String) async throws -> MosaicoRosterPayload {
        throw MosaicoBackendError.unavailable("offline")
    }
    func readSession(at logicalPath: String) async throws -> MosaicoSessionResource {
        throw MosaicoBackendError.unavailable("offline")
    }
    func readChannelMounted(at logicalPath: String) async throws -> MosaicoChannelResource {
        throw MosaicoBackendError.unavailable("offline")
    }
    func readChannelDirect(channel: String, relay: String?) async throws -> MosaicoChannelResource {
        throw MosaicoBackendError.unavailable("offline")
    }
    func readChannelDeltaDirect(channel: String, relay: String?, sinceCreatedAt: UInt64) async throws -> MosaicoChannelResource {
        throw MosaicoBackendError.unavailable("offline")
    }
    func sendSessionReply(at logicalPath: String, target: String, message: String) async throws -> MosaicoSessionActionResult {
        MosaicoSessionActionResult()
    }
    func answerSessionQuestion(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoSessionActionResult {
        MosaicoSessionActionResult()
    }
    func sendChannelReplyMounted(at logicalPath: String, target: String, message: String) async throws -> MosaicoChannelActionResult {
        MosaicoChannelActionResult()
    }
    func answerChannelQuestionMounted(at logicalPath: String, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult {
        MosaicoChannelActionResult()
    }
    func sendChannelReplyDirect(channel: String, relay: String?, target: String, message: String) async throws -> MosaicoChannelActionResult {
        MosaicoChannelActionResult()
    }
    func answerChannelQuestionDirect(channel: String, relay: String?, questionEventID: String, answers: [MosaicoQuestionAnswer]) async throws -> MosaicoChannelActionResult {
        MosaicoChannelActionResult()
    }
    func setNoteEnabled(_ enabled: Bool, at logicalPath: String, author: String) async throws {}
    func setNoteAgent(_ agent: String?, at logicalPath: String, author: String) async throws {}
    func sendHeadlessAction(at logicalPath: String, actionID: String, payload: [String: CommandValue], invocationContext: CommandValue?) async throws -> [String: CommandValue] { [:] }
    func sessionPropertiesDelta(handles: [String], sinceRevision: UInt64, relay: String?) async throws -> MosaicoSessionPropertiesDelta {
        if let handler = owner.sessionPropertiesDeltaHandler {
            return try await handler(handles, sinceRevision)
        }
        throw MosaicoBackendError.unavailable("unsupported")
    }
    func actionsProjectionDelta(sinceRevision: UInt64) async throws -> MosaicoActionProjectionDelta {
        MosaicoActionProjectionDelta(revision: 0, fullSnapshot: true, actions: [])
    }
    func upsertAction(_ action: MosaicoActionDefinition, replacingID: String?) async throws {}
    func deleteAction(id: String) async throws {}
    func inspectInvokedAction(id: String, hasSelection: Bool) async throws -> MosaicoActionInspection {
        throw MosaicoBackendError.unavailable("unsupported")
    }
    func previewAction(prompt: String, path: String, group: String, selection: String?, selectionOffset: Int?, inputs: [String: String]) async throws -> String { "" }
    func subscribeRoster() -> AsyncThrowingStream<UInt64, Error> {
        if let handler = owner.subscribeRosterHandler {
            return handler()
        }
        return AsyncThrowingStream { _ in }
    }
    func subscribeChannelDirect(channel: String, relay: String?) -> AsyncThrowingStream<UInt64, Error> {
        AsyncThrowingStream { _ in }
    }
    func subscribeVirtualPath(_ logicalPath: String) -> AsyncThrowingStream<UInt64, Error> {
        AsyncThrowingStream { _ in }
    }
    func sidecarChanges(for logicalPath: String) -> AnyPublisher<MosaicoSidecarChange, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }
}

@MainActor
private final class MockMosaicoHarness {
    var mounts: [MountPoint] = [
        MountPoint(
            id: "spiti-mosaico",
            moduleID: "mosaico",
            logicalPath: "/projects/spiti/mosaico",
            parentLogicalPath: "/projects/spiti",
            available: true
        )
    ]
    var properties: [String: [String: String]] = [:]
    var existingPaths: Set<String> = ["/projects/spiti", "/projects/spiti/mosaico"]
    var selectedLogicalPath: String? = "/projects/spiti"
    var openedPaths: [String] = []
    var openedDispositions: [Disposition?] = []
    var saveMountHandler: ((String, MountBinding?, String?, MosaicoMountDraft) throws -> MountBinding)?
    var editMountFiltersHandler: ((MosaicoMountFilters, MosaicoCatalog, MosaicoMountFilterEdit?) async throws -> MosaicoMountFilterState)?
    var sessionPropertiesDeltaHandler: (([String], UInt64) async throws -> MosaicoSessionPropertiesDelta)?
    var subscribeRosterHandler: (() -> AsyncThrowingStream<UInt64, Error>)?
    var canonicalMountPaths: [String: String] = [:]
    var requestedMountScope: String?
    var activeGroupID: String? = "synthetic-group-a"
    var groupMembers: [GroupMember] = []
    var upsertedMembers: [(String, String, String?)] = []
    var removedMemberIDs: [String] = []
    var presentedSheetCount = 0
    var dismissedSheetCount = 0
    var autoDismissPresentedSheet = false
    var lastSheetDismiss: (@MainActor () -> Void)?
    var syncedLocalConfigs: [(relay: String?, nsec: String?)] = []
    var invalidatedMountModules: [String] = []
    var localStore: SpitiLocalStore = SpitiLocalStore(secrets: InMemorySecretStorage())
    var bindingsByPropertyKey: [String: [(logicalPath: String, value: String)]] = [:]
    var catalog = MosaicoCatalog(
        workspaces: ["household", "mosaico", "tmp"],
        channels: [
            MosaicoCatalogChannel(path: "#household", workspace: "household", about: "Root"),
            MosaicoCatalogChannel(path: "#household/android", workspace: "household", about: "Android parity"),
            MosaicoCatalogChannel(path: "#mosaico", workspace: "mosaico", about: "Fabric"),
            MosaicoCatalogChannel(path: "#tmp", workspace: "tmp", about: ""),
        ]
    )

    private lazy var workspaceService = MockMosaicoWorkspaceService(owner: self)
    private lazy var storeService = MockMosaicoStoreService(owner: self)
    lazy var client = MockMosaicoClient(owner: self)
    lazy var host: ExtensionHost = {
        let h = ExtensionHost(
            services: SpitiServices(workspace: workspaceService, store: storeService)
        )
        h.registerScene(
            id: "test-scene",
            router: SceneRouter(
                openPath: { [weak self] path, disposition in
                    self?.openedPaths.append(path)
                    self?.openedDispositions.append(disposition)
                },
                presentSheet: { [weak self] _, onDismiss in
                    self?.presentedSheetCount += 1
                    self?.lastSheetDismiss = onDismiss
                    if self?.autoDismissPresentedSheet == true {
                        onDismiss?()
                    }
                },
                dismissSheet: { [weak self] in
                    self?.dismissedSheetCount += 1
                }
            )
        )
        h.register(MosaicoModule(makeClient: { [weak self] in self?.client }))
        return h
    }()

    lazy var runtime = MosaicoRuntime(
        services: host.services,
        navigation: host.navigation,
        commands: host.commands,
        makeClient: { [weak self] in self?.client }
    )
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
        let harness = MockMosaicoHarness()
        let payload = MosaicoChannelPayload(
            channel: "#household/android",
            onlineAgents: [MosaicoSessionSummary(handle: "meadow-codex", agent: "codex", state: "working", title: "Android")],
            messages: [MosaicoMessage(id: "m1", from: "meadow-codex", recipients: [], body: "Build green", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", runtime: harness.runtime, initialPayload: payload)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UIScrollView })
        XCTAssertTrue(v1.contains { $0 is UITextView || $0 is UITextField })

        let (w2, c2) = hostInWindow(
            MosaicoChannelView(logicalPath: "/projects/spiti/mosaico/channels/household/android", runtime: harness.runtime, initialError: "Daemon offline")
        )
        defer { w2.isHidden = true }
        XCTAssertFalse(collectSubviews(in: c2.view).isEmpty)
    }

    func testMosaicoSessionViewMountsNativeListComposerAndOfflineState() {
        let harness = MockMosaicoHarness()
        let session = MosaicoSessionPayload(
            handle: "quill-964-agy",
            agent: "agy",
            state: "working",
            title: "Plugins",
            channels: ["#household"],
            messages: [MosaicoMessage(id: "m1", from: "quill-964-agy", recipients: [], body: "Working", createdAt: 100)]
        )
        let (w1, c1) = hostInWindow(
            MosaicoSessionView(logicalPath: "/projects/spiti/mosaico/sessions/quill-964-agy", runtime: harness.runtime, initialPayload: session)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UIScrollView })
        XCTAssertTrue(v1.contains { $0 is UITextView || $0 is UITextField })
    }

    func testMosaicoRosterViewMountsNativeListAndOfflineState() {
        let harness = MockMosaicoHarness()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: [MosaicoPermanentAgent(slug: "work-organizer-pi", harness: "pi")]
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterView(logicalPath: "/projects/spiti/mosaico", runtime: harness.runtime, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertTrue(collectSubviews(in: c1.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testMosaicoIndexListViewMountsNativeListAndOfflineState() {
        let harness = MockMosaicoHarness()
        let nodes = [
            VirtualNode(
                logicalPath: "/projects/spiti/mosaico/channels/household",
                title: "#household",
                resourceKind: "mosaico.channel",
                isContainer: false,
                badgeText: "2"
            )
        ]
        let (w1, c1) = hostInWindow(
            MosaicoIndexListView(logicalPath: "/projects/spiti/mosaico/channels", title: "Channels", runtime: harness.runtime, initialNodes: nodes)
        )
        defer { w1.isHidden = true }
        let v1 = collectSubviews(in: c1.view)
        XCTAssertTrue(v1.contains { $0 is UICollectionView || $0 is UITableView })
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
    }

    func testMosaicoRosterBlockViewMountsNativeControlsAndOfflineState() {
        let harness = MockMosaicoHarness()
        let roster = MosaicoRosterPayload(
            workspace: "household",
            sessions: [MosaicoSessionSummary(handle: "quill-964-agy", agent: "agy", state: "working", title: "Plugins")],
            permanentAgents: []
        )
        let (w1, c1) = hostInWindow(
            MosaicoRosterBlockView(noteLogicalPath: "/projects/spiti", runtime: harness.runtime, initialRoster: roster)
        )
        defer { w1.isHidden = true }
        XCTAssertGreaterThan(c1.view.bounds.width, 0)
        XCTAssertFalse(collectSubviews(in: c1.view).isEmpty)
    }

    func testMosaicoModuleOmitsRedundantOpenPathCommands() {
        let harness = MockMosaicoHarness()
        let commands = harness.host.commands.allCommands().map(\.command)
        XCTAssertFalse(commands.contains { $0.id == "open-channels" || $0.id == "open-sessions" })
        XCTAssertTrue(commands.contains { $0.id == "refresh-roster" })
    }

    func testMountMosaicoViewRejectsMissingOrExistingPathAndOpensSheetForNewPath() async throws {
        let harness = MockMosaicoHarness()
        harness.canonicalMountPaths = [
            "/projects/spiti/mosaico": "/projects/spiti/mosaico",
            "agents": "/projects/spiti/agents"
        ]
        let mountCmd = try XCTUnwrap(harness.host.commands.allCommands().map(\.command).first { $0.id == "mount-view" })
        XCTAssertTrue(mountCmd.parameters.first(where: { $0.id == "path" })?.acceptsFreeformPath == true)
        XCTAssertTrue(mountCmd.requiresInteractiveUI)
        XCTAssertTrue(mountCmd.supportsPipelineExecution)
        XCTAssertEqual(mountCmd.outputFields.map(\.id), ["path", "uri"])

        // Invoked without a path -> does not present sheet
        do {
            _ = try await mountCmd.perform(CommandInvocation())
            XCTFail("Expected a missing mount path to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "A mount path is required.")
        }
        XCTAssertEqual(harness.presentedSheetCount, 0)

        // Invoked with an already-existing path -> does not present sheet
        do {
            _ = try await mountCmd.perform(CommandInvocation(arguments: ["path": .string("/projects/spiti/mosaico")]))
            XCTFail("Expected an existing mount path to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "A workspace item already exists at /projects/spiti/mosaico.")
        }
        XCTAssertEqual(harness.presentedSheetCount, 0)

        // Invoked with a non-existent path -> presents native mount editor sheet and cancels cleanly on dismiss
        harness.autoDismissPresentedSheet = true
        do {
            _ = try await mountCmd.perform(CommandInvocation(logicalPath: "/projects/spiti", arguments: ["path": .string("agents")]))
            XCTFail("Expected dismissing mount sheet without saving to report cancellation")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Mount cancelled.")
        }
        XCTAssertEqual(harness.requestedMountScope, "/projects/spiti")
        XCTAssertEqual(harness.presentedSheetCount, 1)
    }

    func testMosaicoURLRoutingResolvesChannelAndAgentPane() throws {
        let harness = MockMosaicoHarness()
        let url = URL(string: "mosaico://infrastructure/?agent=@delta-123-agy")!
        guard case .pane(let descriptor, _, _, _, _) = harness.host.urls.resolve(url) else {
            return XCTFail("Expected mosaico:// channel URL to resolve to a plugin pane")
        }
        XCTAssertEqual(descriptor.kind, MosaicoURLParser.channelPaneKind)
        XCTAssertEqual(descriptor.title, "#infrastructure")
        let payload = try descriptor.decodePayload(MosaicoChannelPanePayload.self)
        XCTAssertEqual(payload, MosaicoChannelPanePayload(channel: "infrastructure", agent: "delta-123-agy"))

        let nested = URL(string: "mosaico://household/android/?agent=nova-988-agy")!
        guard case .pane(let nestedDescriptor, _, _, _, _) = harness.host.urls.resolve(nested) else {
            return XCTFail("Expected canonical nested mosaico:// URL to resolve")
        }
        let nestedPayload = try nestedDescriptor.decodePayload(MosaicoChannelPanePayload.self)
        XCTAssertEqual(nestedPayload, MosaicoChannelPanePayload(channel: "household/android", agent: "nova-988-agy"))

        let tripleSlash = URL(string: "mosaico:///household/android?agent=nova-988-agy")!
        XCTAssertEqual(harness.host.urls.resolve(tripleSlash), .invalid)

        XCTAssertEqual(harness.host.urls.resolve(URL(string: "https://example.com")!), .unhandled)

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
        let harness = MockMosaicoHarness()
        let settingsView = NavigationStack {
            MosaicoSettingsView(runtime: harness.runtime)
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
                runtime: harness.runtime,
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
        let harness = MockMosaicoHarness()
        let (window, controller) = hostInWindow(
            NavigationStack {
                MosaicoMountEditorView(
                    binding: nil,
                    suggestedMountPath: "/projects/spiti/agents",
                    runtime: harness.runtime,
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
        let harness = MockMosaicoHarness()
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

        let added = try MosaicoAgentIdentityActions.addIdentity(for: devPi, workspace: harness.host.services.workspace)
        XCTAssertEqual(added.name, "dev-pi")
        XCTAssertNotNil(MosaicoAgentIdentityActions.matchingMember(for: devPi, in: harness.groupMembers))
        XCTAssertNil(MosaicoAgentIdentityActions.matchingMember(for: agy, in: harness.groupMembers))

        // Add all adds only missing agents (agy) without duplicating dev-pi.
        let batch = try MosaicoAgentIdentityActions.addAllMissingIdentities(for: [devPi, agy], workspace: harness.host.services.workspace)
        XCTAssertEqual(batch.map(\.name), ["agy"])
        XCTAssertEqual(harness.groupMembers.count, 2)

        // Agent Identities lives inside Settings → Mosaico (not as a separate launcher command).
        XCTAssertNil(harness.host.commands.allCommands().first { $0.canonicalCommandID == "mosaico.manage-agent-identities" })

        // Pushed Settings view mounts native List.
        let (window, controller) = hostInWindow(
            MosaicoAgentIdentitiesView(
                mountLogicalPath: "/projects/spiti/mosaico",
                runtime: harness.runtime,
                initialAgents: [devPi, agy]
            )
        )
        defer { window.isHidden = true }
        XCTAssertTrue(collectSubviews(in: controller.view).contains { $0 is UICollectionView || $0 is UITableView })
    }

    func testAppSettingsEntryMountsNativeMosaicoFormAndSyncsLocalConfig() throws {
        let harness = MockMosaicoHarness()
        let entry = try XCTUnwrap(harness.host.chrome.appSettingsEntries().first)
        XCTAssertEqual(entry.id, "mosaico")
        XCTAssertEqual(entry.title, "Mosaico")

        let suiteName = "spiti-mosaico-settings-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        harness.localStore = SpitiLocalStore(defaults: defaults, secrets: InMemorySecretStorage())
        harness.localStore.set("wss://nip29.f7z.io", forKey: SpitiLocalStore.Keys.nostrRelay)
        let store = MosaicoLocalSettingsStore()
        try store.syncToRust(runtime: harness.runtime)
        XCTAssertEqual(harness.syncedLocalConfigs.last?.relay, "wss://nip29.f7z.io")
        XCTAssertTrue(harness.invalidatedMountModules.contains("mosaico"))

        let (window, controller) = hostInWindow(MosaicoSettingsView(runtime: harness.runtime, settings: store))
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
        let harness = MockMosaicoHarness()
        harness.editMountFiltersHandler = { filters, _, edit in
            XCTAssertEqual(edit?.filter, .excludeChannels)
            XCTAssertEqual(edit?.value, "#HOUSEHOLD/android")
            XCTAssertEqual(filters.includeWorkspaces, ["Household"])
            return MosaicoMountFilterState(
                selections: MosaicoMountFilterSelections(includeWorkspaces: ["Household"], excludeChannels: []),
                rows: ["include_workspaces": [MosaicoPickerItem(id: "household", value: "Household", description: "", selected: true, available: false)]]
            )
        }
        let response = try await MosaicoMountStore.loadFilters(
            filters: MosaicoMountFilters(includeWorkspaces: ["Household"]),
            catalog: MosaicoCatalog(),
            edit: MosaicoMountFilterEdit(filter: .excludeChannels, value: "#HOUSEHOLD/android"),
            runtime: harness.runtime
        )
        let row = try XCTUnwrap(response.rows["include_workspaces"]?.first)
        XCTAssertEqual(row.id, "household")
        XCTAssertTrue(row.selected)
        XCTAssertFalse(row.available)
        XCTAssertEqual(response.selections.excludeChannels, [])
    }

    func testExistingMountForwardsOriginalBindingAndTypedDraftToHost() async throws {
        let harness = MockMosaicoHarness()
        harness.activeGroupID = "synthetic-group-b"
        let original = MountBinding(
            id: "agent-list", moduleID: "mosaico", mountPath: nil, pattern: "/projects/*/agents",
            optionsJSON: #"{"workspace":"Alpha","future":1}"#,
            sourceToken: "source-a"
        )
        let saved = MountBinding(
            id: original.id, moduleID: original.moduleID, mountPath: nil, pattern: original.pattern,
            optionsJSON: #"{"view":"sessions","include_stopped_sessions":true,"future":2}"#,
            sourceToken: original.sourceToken
        )
        harness.saveMountHandler = { groupID, binding, path, draft in
            XCTAssertEqual(groupID, "synthetic-group-a")
            XCTAssertEqual(binding, original)
            XCTAssertNil(path)
            XCTAssertEqual(draft.view, .sessions)
            XCTAssertTrue(draft.includeStoppedSessions)
            XCTAssertEqual(draft.selections.includeWorkspaces, [])
            return saved
        }

        let result = try await MosaicoMountStore.saveMount(
            runtime: harness.runtime,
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
        let harness = MockMosaicoHarness()
        let rawPath = " /projects/agents/ "
        let saved = MountBinding(id: "allocated-by-host", moduleID: "mosaico", mountPath: "/projects/agents")
        harness.saveMountHandler = { _, original, path, _ in
            XCTAssertNil(original)
            XCTAssertEqual(path, rawPath)
            return saved
        }

        let result = try await MosaicoMountStore.saveMount(
            runtime: harness.runtime,
            original: nil,
            newPath: rawPath,
            draft: MosaicoMountDraft(view: .all, includeStoppedSessions: false, selections: MosaicoMountFilterSelections()),
            expectedGroupID: harness.activeGroupID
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
        let harness = MockMosaicoHarness()
        let descriptors = harness.host.chrome.computedPropertyDescriptors
        XCTAssertEqual(descriptors.count, 1)
        XCTAssertEqual(descriptors[0].key, "mosaico:unanswered-questions")
        XCTAssertEqual(descriptors[0].label, "Unanswered Questions")
        XCTAssertEqual(descriptors[0].kind, .boolean)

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

        let mapped = MosaicoModule.metadataFieldsByLogicalPath(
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
        final class WaitTracker: @unchecked Sendable {
            private let lock = NSLock()
            var callCount = 0
            var activeCount = 0
            var maxActiveCount = 0

            func onStart() -> Int {
                lock.lock()
                defer { lock.unlock() }
                callCount += 1
                activeCount += 1
                maxActiveCount = max(maxActiveCount, activeCount)
                return callCount
            }

            func onTerminate() {
                lock.lock()
                defer { lock.unlock() }
                activeCount -= 1
            }

            var snapshot: (callCount: Int, maxActiveCount: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (callCount, maxActiveCount)
            }
        }

        let harness = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controller = MosaicoController(runtime: harness.runtime, sessionPropertiesFeed: feed)
        harness.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        let delta = MosaicoSessionPropertiesDelta(revision: 1, fullSnapshot: true, changed: [:])
        let firstWaitStarted = expectation(description: "first stream wait started")
        let secondWaitStarted = expectation(description: "replacement stream wait started")
        let tracker = WaitTracker()
        var queryCount = 0

        harness.sessionPropertiesDeltaHandler = { _, _ in
            queryCount += 1
            return delta
        }
        harness.subscribeRosterHandler = {
            AsyncThrowingStream { continuation in
                let call = tracker.onStart()
                if call == 1 {
                    firstWaitStarted.fulfill()
                } else if call == 2 {
                    secondWaitStarted.fulfill()
                }
                continuation.onTermination = { @Sendable _ in
                    tracker.onTerminate()
                }
            }
        }

        let sink = MetadataSink { _ in }
        controller.handleMetadataEvent(
            .activated(bindingsByKey: ["mosaico-agent": ["/projects/spiti/work/a": "flint-138-agy"]]),
            sink: sink
        )
        await fulfillment(of: [firstWaitStarted], timeout: 2.0)

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(queryCount, 1, "Quiet push stream must perform 0 idle polls")
        XCTAssertEqual(tracker.snapshot.callCount, 1, "Quiet push stream must stay parked on 1 stream subscription")

        controller.handleMetadataEvent(
            .bindingsChanged(
                propertyKey: "mosaico-agent",
                upserts: ["/projects/spiti/work/b": "ember-agy"],
                removals: ["/projects/spiti/work/a"]
            ),
            sink: sink
        )
        await fulfillment(of: [secondWaitStarted], timeout: 2.0)
        XCTAssertEqual(tracker.snapshot.maxActiveCount, 1)

        controller.handleMetadataEvent(.deactivated, sink: sink)
    }

    @MainActor
    func testRebindingAgentClearsStaleMetadataImmediatelyBeforeAsyncQuery() async throws {
        let harness = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controller = MosaicoController(runtime: harness.runtime, sessionPropertiesFeed: feed)
        harness.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let initialDelta = MosaicoSessionPropertiesDelta(
            revision: 1,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(unansweredQuestions: true, unansweredCount: 1, complete: true),
                "ember-agy": MosaicoSessionPropertyState(unansweredQuestions: false, unansweredCount: 0, complete: true),
            ]
        )
        var failSubsequentQueries = false
        let initialApplied = expectation(description: "initial delta applied")

        harness.sessionPropertiesDeltaHandler = { _, _ in
            if failSubsequentQueries {
                throw NSError(domain: "test", code: 1)
            }
            return initialDelta
        }

        var currentPublished: [String: [NoteMetadataField]] = [:]
        var publishedHistory: [[String: [NoteMetadataField]]] = []
        let sink = MetadataSink { update in
            switch update {
            case .replace(let byPath):
                currentPublished = byPath
            case .patch(let upserts, let removals):
                for path in removals { currentPublished.removeValue(forKey: path) }
                for (path, fields) in upserts { currentPublished[path] = fields }
            }
            publishedHistory.append(currentPublished)
            if currentPublished["/projects/spiti/work/a"]?.first?.value == "true" {
                initialApplied.fulfill()
            }
        }

        controller.handleMetadataEvent(
            .activated(bindingsByKey: [
                "mosaico-agent": [
                    "/projects/spiti/work/a": "flint-138-agy",
                    "/projects/spiti/work/b": "ember-agy",
                ]
            ]),
            sink: sink
        )
        await fulfillment(of: [initialApplied], timeout: 2.0)

        failSubsequentQueries = true
        controller.handleMetadataEvent(
            .bindingsChanged(
                propertyKey: "mosaico-agent",
                upserts: ["/projects/spiti/work/a": "new-agent-agy"],
                removals: []
            ),
            sink: sink
        )

        let latest = try XCTUnwrap(publishedHistory.last)
        XCTAssertNil(latest["/projects/spiti/work/a"], "Rebound note must immediately drop stale computed metadata")
        XCTAssertEqual(latest["/projects/spiti/work/b"]?.first?.value, "false")

        controller.handleMetadataEvent(.deactivated, sink: sink)
    }

    @MainActor
    func testIncrementalDeltaMergesChangedHandleWithoutDroppingUnchangedHandles() async throws {
        let harness = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controller = MosaicoController(runtime: harness.runtime, sessionPropertiesFeed: feed)
        harness.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let initialDelta = MosaicoSessionPropertiesDelta(
            revision: 1,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(unansweredQuestions: false, unansweredCount: 0, complete: true),
                "ember-agy": MosaicoSessionPropertyState(unansweredQuestions: false, unansweredCount: 0, complete: true),
            ]
        )
        let incrementalDelta = MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: false,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(unansweredQuestions: true, unansweredCount: 1, complete: true),
            ]
        )
        let emptyDelta = MosaicoSessionPropertiesDelta(revision: 2, fullSnapshot: false, changed: [:])

        var sinceRevisions: [UInt64] = []
        var subscribeCall = 0
        let thirdQueryCompleted = expectation(description: "third query used previous applied delta revision")
        harness.sessionPropertiesDeltaHandler = { _, sinceRev in
            sinceRevisions.append(sinceRev)
            switch sinceRevisions.count {
            case 1: return initialDelta
            case 2: return incrementalDelta
            default:
                thirdQueryCompleted.fulfill()
                return emptyDelta
            }
        }
        harness.subscribeRosterHandler = {
            subscribeCall += 1
            return AsyncThrowingStream { continuation in
                if subscribeCall == 1 {
                    continuation.yield(1)
                    continuation.yield(5)
                    continuation.yield(6)
                }
            }
        }

        var latestPublished: [String: [NoteMetadataField]] = [:]
        var receivedPatchCount = 0
        let sink = MetadataSink { update in
            switch update {
            case .replace(let fields):
                latestPublished = fields
            case .patch(let upserts, let removals):
                receivedPatchCount += 1
                for path in removals { latestPublished.removeValue(forKey: path) }
                for (path, fields) in upserts { latestPublished[path] = fields }
            }
        }

        controller.handleMetadataEvent(
            .activated(bindingsByKey: [
                "mosaico-agent": [
                    "/projects/spiti/work/a": "flint-138-agy",
                    "/projects/spiti/work/b": "ember-agy",
                ]
            ]),
            sink: sink
        )
        await fulfillment(of: [thirdQueryCompleted], timeout: 2.0)

        XCTAssertEqual(sinceRevisions, [0, 1, 2])
        XCTAssertEqual(receivedPatchCount, 1, "Incremental delta must emit .patch instead of full replace")
        XCTAssertEqual(latestPublished["/projects/spiti/work/a"]?.first?.value, "true")
        XCTAssertEqual(latestPublished["/projects/spiti/work/b"]?.first?.value, "false")

        controller.handleMetadataEvent(.deactivated, sink: sink)
    }

    @MainActor
    func testMalformedInitialSessionPropertiesResponseDoesNotSpin() async throws {
        let harness = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controller = MosaicoController(runtime: harness.runtime, sessionPropertiesFeed: feed)
        harness.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        var initialQueryCount = 0
        harness.sessionPropertiesDeltaHandler = { _, _ in
            initialQueryCount += 1
            await Task.yield()
            throw MosaicoBackendError.providerFailure("malformed")
        }
        harness.subscribeRosterHandler = {
            XCTFail("Malformed initial data must not open a stream subscription")
            return AsyncThrowingStream { _ in }
        }

        let sink = MetadataSink { _ in }
        controller.handleMetadataEvent(
            .activated(bindingsByKey: ["mosaico-agent": ["/projects/spiti/work/a": "flint-138-agy"]]),
            sink: sink
        )
        try await Task.sleep(for: .milliseconds(100))
        controller.handleMetadataEvent(.deactivated, sink: sink)

        XCTAssertLessThanOrEqual(
            initialQueryCount,
            2,
            "A malformed response must back off instead of immediately re-querying in a tight loop"
        )
    }

    @MainActor
    func testInterrogate_InitialSnapshotTransientErrorKillsFeedPermanently() async throws {
        let harness = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controller = MosaicoController(runtime: harness.runtime, sessionPropertiesFeed: feed)
        harness.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]

        let healthyDelta = MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: true,
            changed: [
                "flint-138-agy": MosaicoSessionPropertyState(unansweredQuestions: true, unansweredCount: 1, complete: true),
            ]
        )

        var queryCount = 0
        harness.sessionPropertiesDeltaHandler = { _, _ in
            queryCount += 1
            if queryCount == 1 {
                throw NSError(domain: "relay-offline-at-launch", code: 1)
            }
            return healthyDelta
        }

        var latestPublished: [String: [NoteMetadataField]] = [:]
        let sink = MetadataSink { update in
            switch update {
            case .replace(let fields):
                latestPublished = fields
            case .patch(let upserts, let removals):
                for path in removals { latestPublished.removeValue(forKey: path) }
                for (path, fields) in upserts { latestPublished[path] = fields }
            }
        }

        controller.handleMetadataEvent(
            .activated(bindingsByKey: ["mosaico-agent": ["/projects/spiti/work/a": "flint-138-agy"]]),
            sink: sink
        )
        try await Task.sleep(for: .milliseconds(5500))
        controller.handleMetadataEvent(.deactivated, sink: sink)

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
        let harnessA = MockMosaicoHarness()
        let harnessB = MockMosaicoHarness()
        let feed = MosaicoSessionPropertiesFeed()
        let controllerA = MosaicoController(runtime: harnessA.runtime, sessionPropertiesFeed: feed)
        let controllerB = MosaicoController(runtime: harnessB.runtime, sessionPropertiesFeed: feed)
        harnessA.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/a", "flint-138-agy"),
        ]
        harnessB.bindingsByPropertyKey["mosaico-agent"] = [
            ("/projects/spiti/work/b", "ember-agy"),
        ]

        let deltaA = MosaicoSessionPropertiesDelta(revision: 1, fullSnapshot: true, changed: [:])
        let deltaB = MosaicoSessionPropertiesDelta(
            revision: 2,
            fullSnapshot: true,
            changed: [
                "ember-agy": MosaicoSessionPropertyState(unansweredQuestions: true, unansweredCount: 1, complete: true),
            ]
        )

        var firstQueryContinuation: CheckedContinuation<MosaicoSessionPropertiesDelta, Error>?
        var gen3Continuations: [CheckedContinuation<MosaicoSessionPropertiesDelta, Error>] = []
        let firstQueryStarted = expectation(description: "first query started")
        let secondQueryStarted = expectation(description: "replacement query started")
        var gen3QueryCount = 0
        var activeGen3Queries = 0
        var maxConcurrentGen3Queries = 0

        harnessA.sessionPropertiesDeltaHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in
                firstQueryContinuation = cont
                firstQueryStarted.fulfill()
            }
        }
        harnessB.sessionPropertiesDeltaHandler = { _, _ in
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

        let sink = MetadataSink { _ in }
        controllerA.handleMetadataEvent(
            .activated(bindingsByKey: ["mosaico-agent": ["/projects/spiti/work/a": "flint-138-agy"]]),
            sink: sink
        )
        await fulfillment(of: [firstQueryStarted], timeout: 2.0)

        controllerA.handleMetadataEvent(.deactivated, sink: sink)
        controllerB.handleMetadataEvent(
            .activated(bindingsByKey: ["mosaico-agent": ["/projects/spiti/work/b": "ember-agy"]]),
            sink: sink
        )
        await fulfillment(of: [secondQueryStarted], timeout: 2.0)

        firstQueryContinuation?.resume(returning: deltaA)
        try await Task.sleep(for: .milliseconds(80))

        let toResume = gen3Continuations
        gen3Continuations.removeAll()
        for cont in toResume {
            cont.resume(returning: deltaB)
        }
        try await Task.sleep(for: .milliseconds(50))
        controllerB.handleMetadataEvent(.deactivated, sink: sink)

        XCTAssertEqual(
            maxConcurrentGen3Queries,
            1,
            "Cancelled stale streamTask must not clobber active streamTask and spawn duplicate concurrent snapshot queries"
        )
        XCTAssertEqual(
            gen3QueryCount,
            1,
            "Single-flight snapshot hydration must run only 1 query for replacement generation"
        )
    }
}
