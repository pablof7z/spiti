import XCTest
@testable import Spiti

final class PinnedCommandsTests: XCTestCase {
    func testPinnedOpenDispositionWireRoundTripAndIllegalVariants() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for option in PinnedOpenDisposition.allCases {
            let data = try encoder.encode(option)
            let decoded = try decoder.decode(PinnedOpenDisposition.self, from: data)
            XCTAssertEqual(decoded, option)
            XCTAssertEqual(PinnedOpenDisposition(openDisposition: option.openDisposition), option)
        }

        XCTAssertNil(PinnedOpenDisposition(openDisposition: .externalApp))
        XCTAssertNil(PinnedOpenDisposition(openDisposition: .split(.left)))
        XCTAssertNil(PinnedOpenDisposition(openDisposition: .split(.up)))
    }

    func testSharedPinnedCommandTargetWireFormatAndLocalPresetExclusion() throws {
        let cmdTarget = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [
                NewNoteCommandArgs.template: .string("/templates/bug"),
                NewNoteCommandArgs.directory: .string("work"),
            ]
        )
        let sharedTarget = try XCTUnwrap(SharedPinnedCommandTarget(commandTarget: cmdTarget))
        XCTAssertEqual(sharedTarget.commandTarget, cmdTarget)

        // Device-local presets and ephemeral scoped commands cannot enter shared `.settings.json`.
        XCTAssertNil(SharedPinnedCommandTarget(commandTarget: .launcherPreset(id: UUID())))
        XCTAssertNil(SharedPinnedCommandTarget(commandTarget: .boundCommand(id: "page-settings", scope: CanonicalLogicalPath("/projects"))))

        let pin = PathPinnedCommand(
            id: "bug-report",
            target: sharedTarget,
            disposition: .splitRight,
            label: "Bug Report",
            icon: "ant",
            order: 0
        )
        var node = SettingsNode()
        node.pinnedCommands = [pin]

        let json = try XCTUnwrap(node.jsonString())
        XCTAssertTrue(json.contains("\"pinned_commands\""))
        XCTAssertTrue(json.contains("\"command_id\""))
        XCTAssertTrue(json.contains("\"workspace.new-note\""))
        XCTAssertTrue(json.contains("\"split_right\""))
        XCTAssertFalse(json.contains("\"quick_actions\""))

        let parsed = try XCTUnwrap(SettingsNode.fromJSON(json))
        let decodedPins = try XCTUnwrap(parsed.pinnedCommands)
        XCTAssertEqual(decodedPins.count, 1)
        XCTAssertEqual(decodedPins[0].id, "bug-report")
        XCTAssertEqual(decodedPins[0].target, sharedTarget)
        XCTAssertEqual(decodedPins[0].disposition, .splitRight)
        XCTAssertEqual(decodedPins[0].label, "Bug Report")
        XCTAssertEqual(decodedPins[0].icon, "ant")
    }

    func testPathPinnedCommandResolverAncestorMergeDeepestWins() {
        var rootNode = SettingsNode()
        rootNode.pinnedCommands = [
            PathPinnedCommand(
                id: "new-bug",
                target: .command(id: CommandID.newNote, arguments: [NewNoteCommandArgs.directory: "work"]),
                disposition: .splitRight,
                label: "Root Bug",
                order: 0
            ),
            PathPinnedCommand(
                id: "open-inbox",
                target: .path(CanonicalLogicalPath("/inbox")),
                disposition: .newTab,
                label: "Inbox",
                order: 1
            ),
        ]

        var spitiNode = SettingsNode()
        spitiNode.pinnedCommands = [
            PathPinnedCommand(
                id: "new-bug",
                target: .command(id: CommandID.newNote, arguments: [NewNoteCommandArgs.template: "/templates/spiti-bug"]),
                disposition: .currentPane,
                label: "Spiti Bug",
                order: 0
            ),
        ]

        let shared: [String: SettingsNode] = [
            "/": rootNode,
            "/projects/spiti": spitiNode,
        ]

        let resolved = PathPinnedCommandResolver.resolve(
            in: CanonicalLogicalPath("/projects/spiti/editor"),
            shared: shared
        )
        XCTAssertEqual(resolved.map(\.pin.id), ["new-bug", "open-inbox"])
        XCTAssertEqual(resolved[0].pin.label, "Spiti Bug")
        XCTAssertEqual(resolved[0].definedAtScopePath, CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(resolved[1].definedAtScopePath, .root)

        let inherited = PathPinnedCommandResolver.resolveInherited(
            in: CanonicalLogicalPath("/projects/spiti"),
            shared: shared
        )
        XCTAssertEqual(inherited.map(\.pin.id), ["open-inbox"])
    }

    func testLauncherPinStoreV3PersistsTargetAndDisposition() {
        let suite = "spiti.pinned-commands.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let pinStore = LauncherPinStore(namespace: "test", defaults: defaults)
        let target = CommandTarget.command(
            id: CommandID.newNote,
            boundArguments: [NewNoteCommandArgs.template: .string("/templates/meeting")]
        )
        XCTAssertTrue(pinStore.togglePin(target, disposition: .splitRight))
        XCTAssertTrue(pinStore.isPinned(target))
        XCTAssertEqual(pinStore.disposition(for: target), .splitRight)

        let reloaded = LauncherPinStore(namespace: "test", defaults: defaults)
        XCTAssertEqual(reloaded.pinnedTargets(), [target])
        XCTAssertEqual(reloaded.disposition(for: target), .splitRight)
    }

    @MainActor
    func testParameterizedCommandCatalogCoversBuiltInNewNote() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-cmd-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("templates/bug.md", text: "---\ntype: template\n---\n# Bug Report\n")
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")

        let catalog = store.commandCatalog
        XCTAssertFalse(catalog.isParameterized(.command(id: CommandID.newNote)))
        XCTAssertEqual(
            catalog.pathParameterIDs(for: CommandID.newNote),
            [NewNoteCommandArgs.template, NewNoteCommandArgs.directory]
        )

        let templateCompletions = await catalog.completeArgument(
            canonicalCommandID: CommandID.newNote,
            parameterID: NewNoteCommandArgs.template,
            query: "bug",
            boundArguments: [:]
        )
        XCTAssertEqual(templateCompletions.map(\.id), ["/templates/bug"])

        let title = catalog.formattedTitle(
            canonicalCommandID: CommandID.newNote,
            boundArguments: [
                NewNoteCommandArgs.template: .string("/templates/bug"),
                NewNoteCommandArgs.directory: .string("work"),
            ]
        )
        XCTAssertEqual(title, "New Bug Report in work")
    }
}
