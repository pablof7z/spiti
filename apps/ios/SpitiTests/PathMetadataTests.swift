import XCTest
@testable import Spiti

final class PathMetadataTests: XCTestCase {
    func testPrecedenceLoroOverridesFrontmatterAndSourcesUpdateIndependently() {
        var store = PathMetadataStore()
        let loroDate = Date(timeIntervalSince1970: 1_700_000_000)
        let staleDate = Date(timeIntervalSince1970: 1_600_000_000)

        store.update(
            path: "notes/plan.md",
            source: .frontmatter,
            fields: [
                PathMetadataField(
                    key: "created_at",
                    label: "Created",
                    value: .date(staleDate),
                    isReadOnly: false,
                    source: .frontmatter
                ),
                PathMetadataField(
                    key: "status",
                    label: "Status",
                    value: .text("done"),
                    isReadOnly: false,
                    source: .frontmatter
                ),
            ]
        )
        store.update(
            path: "notes/plan.md",
            source: .loro,
            fields: PathMetadataStore.loroFields(
                createdAt: loroDate,
                createdByID: nil,
                createdByName: "Pablo",
                updatedAt: loroDate,
                updatedByID: nil,
                updatedByName: "Eleni"
            )
        )
        store.replaceSource(.presence, byPath: [
            "notes/plan.md": [
                PathMetadataField(
                    key: "active_presence",
                    label: "Active",
                    value: .text("Eleni"),
                    isReadOnly: true,
                    source: .presence
                )
            ]
        ])

        let merged = store.fields(for: "notes/plan.md")
        let created = merged.first(where: { $0.key == "created_at" })
        XCTAssertEqual(created?.source, .loro)
        XCTAssertEqual(created?.value, .date(loroDate))
        XCTAssertEqual(created?.isReadOnly, true)

        // Updating presence slice to empty leaves Loro and Frontmatter untouched.
        store.replaceSource(.presence, byPath: [:])
        let afterPresenceClear = store.readOnlyFields(for: "notes/plan.md")
        XCTAssertEqual(afterPresenceClear.map(\.key), ["created_at", "created_by", "updated_at", "updated_by"])
        XCTAssertTrue(store.fields(for: "notes/plan.md").contains(where: { $0.key == "status" }))
    }

    @MainActor
    func testWorkspaceStoreExposesReadOnlyLoroMetadataAfterCreateAndReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setDisplayName("Pablo")
        let path = store.createNote(title: "Inspector Info")

        let initialFields = store.readOnlyMetadataFields(for: path)
        XCTAssertTrue(initialFields.contains(where: { $0.key == "created_at" && $0.isReadOnly }))
        XCTAssertTrue(initialFields.contains(where: { $0.key == "updated_at" && $0.isReadOnly }))

        try store.reload()
        let reloadedFields = store.readOnlyMetadataFields(for: path)
        XCTAssertTrue(reloadedFields.contains(where: { $0.key == "created_at" && $0.source == .loro }))
        XCTAssertTrue(reloadedFields.contains(where: { $0.key == "updated_at" && $0.source == .loro }))
        // Local workspace without roster stays consistent across didWrite and reload.
        XCTAssertEqual(
            initialFields.first(where: { $0.key == "created_by" }),
            reloadedFields.first(where: { $0.key == "created_by" })
        )
    }

    @MainActor
    func testMoveNodePreservesReadOnlyMetadata() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("notes/original.md", text: "# Original\n")
        XCTAssertFalse(store.readOnlyMetadataFields(for: "notes/original.md").isEmpty)

        let node = WorkspaceSidebarNode(
            id: "notes/original.md",
            title: "Original",
            notePath: "notes/original.md",
            logicalPath: "notes/original",
            childDirectory: "notes/original",
            isDirectory: false,
            iconKind: .document,
            icon: nil,
            children: nil
        )
        let moved = try XCTUnwrap(store.moveNode(node, toDirectory: "archive"))
        let fieldsAfterMove = store.readOnlyMetadataFields(for: moved.primaryNewPath)
        XCTAssertTrue(fieldsAfterMove.contains(where: { $0.key == "created_at" && $0.source == .loro }))
        XCTAssertTrue(fieldsAfterMove.contains(where: { $0.key == "updated_at" && $0.source == .loro }))
    }

    @MainActor
    func testDocumentTitlePropertiesFollowFolderAndExistingWriter() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        try store.notes.createGroup(name: "Household", displayName: "Alex", localFixture: true)
        try store.reload()

        let path = "Work/Nested/task.md"
        let text = """
        ---
        Phase: implementation
        status: open
        hidden: private
        unread: custom
        mosaico-agent: stale-assignment
        reviewer: household-member:11111111-1111-4111-8111-111111111111
        ---
        # Task
        """
        store.edit(path, text: text)
        let landing = "Work/" + WorkspacePath.rootStoragePath
        store.edit(landing, text: text)
        try store.notes.setPathSettings(
            path: "/Work",
            settingsJson: """
            {"title_properties":["phase","missing","reviewer","updated_at","updated_by","status","mosaico-agent"]}
            """
        )
        try store.reload()

        func titleFields(_ path: String) -> [PathMetadataField] {
            store.documentTitleProperties(for: path, document: NoteDocument(store.text(for: path)))
        }
        let keys = ["phase", "updated_at", "updated_by", "status"]
        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            path: [PathMetadataField(
                key: "mosaico-agent",
                label: "Mosaico agent",
                value: .text("@test-agent"),
                isReadOnly: true,
                source: .plugin("mosaico")
            )]
        ])
        XCTAssertEqual(titleFields(path).map(\.key), keys + ["mosaico-agent"])
        XCTAssertEqual(titleFields(path).last?.value, .text("@test-agent"))
        XCTAssertTrue(store.notesRowPropertyOptions.contains { $0.key == .custom("unread") })
        XCTAssertEqual(titleFields(landing).map(\.key).prefix(4), keys[...])
        XCTAssertTrue(store.documentTitleProperties(for: "Elsewhere/task.md", document: NoteDocument(text)).isEmpty)
        XCTAssertEqual(titleFields(path).first(where: { $0.key == "updated_by" })?.value.displayText(), "Alex")

        try store.notes.setFolderTitleProperties(scopePath: "/work/nested", keys: [])
        try store.reload()
        XCTAssertTrue(titleFields(path).isEmpty)
        try store.notes.setFolderTitleProperties(scopePath: "/Work/Nested", keys: ["status"])
        try store.reload()
        XCTAssertEqual(titleFields(path).map(\.key), ["status"])

        try store.notes.saveNote(path: path, markdown: text.replacingOccurrences(of: "status: open", with: "status: done"))
        try store.reload()
        XCTAssertEqual(titleFields(path).map(\.value), [.text("done")])

        try store.notes.setFolderTitleProperties(scopePath: "/Work/Nested", keys: nil)
        try store.reload()
        XCTAssertEqual(titleFields(path).map(\.key), keys + ["mosaico-agent"])
    }

    func testTitlePropertiesInheritAcrossCombiningMarkPathBoundary() {
        let path = "/work/\u{301}leaf"
        let rules = ["/work": ["phase"]]
        XCTAssertEqual(LayeredSettingsResolver.folderTitleProperties(at: path + "/note", rules: rules), ["phase"])
        let catalog = LogicalPathCatalog(storagePaths: ["work/\u{301}leaf/note.md"])
        XCTAssertTrue(catalog.hasDescendant(of: "/work"))

        let distinct = "/work/plain\u{00a0}"
        let separateRules = ["/work/plain": ["phase"], distinct: ["status"]]
        XCTAssertEqual(LayeredSettingsResolver.folderTitleProperties(at: distinct, rules: separateRules), ["status"])
        XCTAssertEqual(LayeredSettingsResolver.folderTitleProperties(at: distinct + "/note", rules: separateRules), ["status"])
    }

    func testFilesystemMetadataKeysAreReservedInNoteDocument() {
        let legacy = NoteDocument(
            "---\nCreated by: \"[@Pablo](household-member:11111111-1111-4111-8111-111111111111)\"\ncreated_at: 2026-12-01\nstatus: open\n---\n# Body\n"
        )
        XCTAssertEqual(legacy.userProperties.map(\.key), ["status"])
        for key in ["created_at", "Created by", "created_by", "updated_at", "updated_by"] {
            XCTAssertThrowsError(try NoteDocument("# Body\n").settingProperty(key: key, value: "x"))
        }
    }
}
