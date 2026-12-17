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
    }
}
