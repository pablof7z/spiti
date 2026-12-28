import SpitiPluginKit
import XCTest
@testable import Spiti

final class PinnedCommandsTests: XCTestCase {
    func testPathPinnedCommandWireFormatAndCanonicalDispositionArguments() throws {
        let pin = PathPinnedCommand(
            id: "bug-report",
            commandID: CommandID.newNote,
            arguments: [
                NewNoteCommandArgs.template: "/templates/bug",
                NewNoteCommandArgs.directory: "work",
                CommandParameterID.disposition: OpenDisposition.splitRight.wireValue,
                CommandParameterID.splitSize: SplitPaneSize.fraction(0.33).wireValue,
            ],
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
        XCTAssertTrue(json.contains("\"split-right\""))
        XCTAssertTrue(json.contains("\"33%\""))
        XCTAssertFalse(json.contains("\"quick_actions\""))
        XCTAssertFalse(json.contains("\"split_right\""))

        let parsed = try XCTUnwrap(SettingsNode.fromJSON(json))
        let decodedPins = try XCTUnwrap(parsed.pinnedCommands)
        XCTAssertEqual(decodedPins.count, 1)
        XCTAssertEqual(decodedPins[0].id, "bug-report")
        XCTAssertEqual(decodedPins[0].commandID, CommandID.newNote)
        XCTAssertEqual(decodedPins[0].arguments[CommandParameterID.disposition], "split-right")
        XCTAssertEqual(decodedPins[0].arguments[CommandParameterID.splitSize], "33%")
        XCTAssertEqual(decodedPins[0].label, "Bug Report")
        XCTAssertEqual(decodedPins[0].icon, "ant")
    }

    func testPathPinnedCommandResolverAncestorMergeDeepestWins() {
        var rootNode = SettingsNode()
        rootNode.pinnedCommands = [
            PathPinnedCommand(
                id: "new-bug",
                commandID: CommandID.newNote,
                arguments: [
                    NewNoteCommandArgs.directory: "work",
                    CommandParameterID.disposition: OpenDisposition.splitRight.wireValue,
                ],
                label: "Root Bug",
                order: 0
            ),
            PathPinnedCommand(
                id: "open-inbox",
                commandID: CommandID.openURI,
                arguments: [
                    "uri": "/inbox",
                    CommandParameterID.disposition: OpenDisposition.newTab.wireValue,
                ],
                label: "Inbox",
                order: 1
            ),
        ]

        var spitiNode = SettingsNode()
        spitiNode.pinnedCommands = [
            PathPinnedCommand(
                id: "new-bug",
                commandID: CommandID.newNote,
                arguments: [
                    NewNoteCommandArgs.template: "/templates/spiti-bug",
                    CommandParameterID.disposition: OpenDisposition.currentPane.wireValue,
                ],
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

    func testLauncherPinStorePersistsTarget() {
        let suite = "spiti.pinned-commands.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let pinStore = LauncherPinStore(namespace: "test", defaults: defaults)
        let target = CommandTarget.pipeline(id: UUID())
        XCTAssertTrue(pinStore.togglePin(target))
        XCTAssertTrue(pinStore.isPinned(target))

        let reloaded = LauncherPinStore(namespace: "test", defaults: defaults)
        XCTAssertEqual(reloaded.pinnedTargets(), [target])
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
        let newNoteDesc = try XCTUnwrap(catalog.command(id: CommandID.newNote))
        XCTAssertFalse(newNoteDesc.parameters.isEmpty)
        XCTAssertEqual(
            catalog.pathParameterIDs(for: CommandID.newNote),
            [NewNoteCommandArgs.template, NewNoteCommandArgs.directory]
        )

        let templateParam = try XCTUnwrap(newNoteDesc.parameters.first(where: { $0.id == NewNoteCommandArgs.template }))
        let templateCompletions = await catalog.completeArgument(
            canonicalCommandID: CommandID.newNote,
            parameter: templateParam,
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
        XCTAssertEqual(title, "New Bug Report in Work")
    }
}
