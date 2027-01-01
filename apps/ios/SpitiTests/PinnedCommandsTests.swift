import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class PinnedCommandsTests: XCTestCase {
    func testPinnedCommandsResolveOrderedIDsAcrossAncestors() throws {
        let root = try JSONDecoder().decode(SettingsNode.self, from: Data("""
        {"pinned_commands":["workspace.new-note","workspace.open-uri"]}
        """.utf8))
        let project = try JSONDecoder().decode(SettingsNode.self, from: Data("""
        {"pinned_commands":["layout.switch","workspace.new-note"]}
        """.utf8))
        let resolved = PinnedCommandResolver.resolve(
            in: CanonicalLogicalPath("/projects/spiti/editor"),
            shared: ["/": root, "/projects/spiti": project]
        )
        XCTAssertEqual(resolved.map(\.commandID), [CommandID.layoutSwitch, CommandID.newNote, CommandID.openURI])
        XCTAssertEqual(resolved[0].definedAtScopePath, CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(resolved[1].definedAtScopePath, CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(resolved[2].definedAtScopePath, CanonicalLogicalPath("/"))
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
        store.edit("projects/spiti.md", text: "# Spiti+\n")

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
