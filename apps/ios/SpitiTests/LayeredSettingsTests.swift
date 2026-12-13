import XCTest
@testable import Spiti

final class LayeredSettingsTests: XCTestCase {
    private let groupKey = "11111111-1111-1111-1111-111111111111"

    private func node(font: FontSetting?, extra: [String: SettingsJSONValue] = [:]) -> SettingsNode {
        var n = SettingsNode(raw: extra)
        n.appearanceFont = font
        return n
    }

    func testPrecedenceRules() {
        var local = LocalSettingsDocument()
        let shared: [String: SettingsNode] = [
            "/": node(font: .mono),
            "/path1": node(font: .default),
        ]

        // 1. App-level default (unset) + shared "/" mono -> mono
        let r1 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/notes/a", local: local, shared: shared)
        XCTAssertEqual(r1.value, .mono)
        XCTAssertEqual(r1.source, .sharedPath("/"))

        // 2. App-level explicit serif + shared "/" mono -> serif beats shared "/"
        LayeredSettingsResolver.setAppFont(.serif, in: &local)
        let r2 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/notes/a", local: local, shared: shared)
        XCTAssertEqual(r2.value, .serif)
        XCTAssertEqual(r2.source, .appPersonal)

        // 3. Shared "/path1" explicit default overrides both shared "/" and app-level serif
        let r3 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/path3", local: local, shared: shared)
        XCTAssertEqual(r3.value, .default)
        XCTAssertEqual(r3.source, .sharedPath("/path1"))

        // 4. Personal "/path1/path2" beats shared "/path1"
        LayeredSettingsResolver.setPersonalPathFont(.serif, groupKey: groupKey, path: "/path1/path2", local: &local, shared: shared)
        let r4 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/file", local: local, shared: shared)
        XCTAssertEqual(r4.value, .serif)
        XCTAssertEqual(r4.source, .personalPath("/path1/path2"))

        // 5. Deeper shared "/path1/path2" beats shallower personal "/path1"
        var localShallow = LocalSettingsDocument()
        let sharedDeep: [String: SettingsNode] = [
            "/path1/path2": node(font: .mono)
        ]
        LayeredSettingsResolver.setPersonalPathFont(.serif, groupKey: groupKey, path: "/path1", local: &localShallow, shared: sharedDeep)
        let r5 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/file", local: localShallow, shared: sharedDeep)
        XCTAssertEqual(r5.value, .mono)
        XCTAssertEqual(r5.source, .sharedPath("/path1/path2"))

        // 6. Personal beats shared at the same depth
        LayeredSettingsResolver.setPersonalPathFont(.custom("PT Mono"), groupKey: groupKey, path: "/path1/path2", local: &localShallow, shared: sharedDeep)
        let r6 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/file", local: localShallow, shared: sharedDeep)
        XCTAssertEqual(r6.value, .custom("PT Mono"))
        XCTAssertEqual(r6.source, .personalPath("/path1/path2"))
    }

    func testAutoPruningPersonalAndSharedOverrides() {
        var local = LocalSettingsDocument()
        var shared: [String: SettingsNode] = [
            "/path1": node(font: .mono)
        ]

        // Personal override at /path1/path2 = serif, then back to mono -> pruned!
        LayeredSettingsResolver.setPersonalPathFont(.serif, groupKey: groupKey, path: "/path1/path2", local: &local, shared: shared)
        XCTAssertEqual(local.groupPaths[groupKey]?["/path1/path2"]?.appearanceFont, .serif)

        LayeredSettingsResolver.setPersonalPathFont(.mono, groupKey: groupKey, path: "/path1/path2", local: &local, shared: shared)
        XCTAssertNil(local.groupPaths[groupKey])

        // Changing /path1 later cascades to /path1/path2 automatically
        shared["/path1"] = node(font: .serif)
        let afterCascade = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2", local: local, shared: shared)
        XCTAssertEqual(afterCascade.value, .serif)

        // Shared override at /path1/path2 = mono, preserving unknown `members` key, then back to serif -> font pruned, members kept!
        let target = SettingsPathTarget(scopePath: "/path1/path2", isDirectory: true, displayTitle: "/path1/path2")
        shared["/path1/path2"] = node(font: .mono, extra: ["members": .array([.string("pablo")])])
        let prunedWithUnknown = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(.serif, target: target, shared: shared)
        XCTAssertEqual(prunedWithUnknown.directoryPath, "/path1/path2")
        XCTAssertNil(prunedWithUnknown.node?.appearanceFont)
        XCTAssertEqual(prunedWithUnknown.node?.raw["members"], .array([.string("pablo")]))

        // When no unknown keys exist, pruning returns nil node (deleting the `.settings.json` file)
        shared["/path1/path2"] = node(font: .mono)
        let prunedEmpty = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(.serif, target: target, shared: shared)
        XCTAssertNil(prunedEmpty.node)
    }

    func testNamedPageTargetsContainingDirectoryChildrenAndAffectsDescendants() {
        var shared: [String: SettingsNode] = [:]
        let athensTarget = LayeredSettingsResolver.target(forNotePath: "trips/athens.md", title: "Athens")
        XCTAssertFalse(athensTarget.isDirectory)
        XCTAssertEqual(athensTarget.scopePath, "/trips/athens")

        let write = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(.serif, target: athensTarget, shared: shared)
        XCTAssertEqual(write.directoryPath, "/trips")
        XCTAssertEqual(write.node?.child(named: "athens")?.appearanceFont, .serif)
        shared[write.directoryPath] = write.node

        let local = LocalSettingsDocument()
        // Affects athens.md AND athens/partenon.md, NOT sibling rome.md
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens.md"), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens/partenon.md"), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/rome.md"), local: local, shared: shared).value,
            .default
        )
    }

    func testLocalSettingsStorePersistenceRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LocalSettingsStore(storageDirectory: dir)
        var doc = store.load()
        LayeredSettingsResolver.setAppFont(.custom("PT Mono"), in: &doc)
        try store.save(doc)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.app.appearanceFont, .custom("PT Mono"))

        LayeredSettingsResolver.setAppFont(.default, in: &doc)
        try store.save(doc)
        XCTAssertNil(store.load().app.appearanceFont)
    }

    func testTypographyFallbackAndSequentialTraits() {
        // Missing font falls back safely without crashing
        let missingMono = AppearanceTypography.uiFont(for: .custom("NonExistent Super Mono"), textStyle: .body)
        XCTAssertTrue(missingMono.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))

        let missingProse = AppearanceTypography.uiFont(for: .custom("NonExistent Fancy Font"), textStyle: .body)
        XCTAssertGreaterThan(missingProse.pointSize, 0)

        // Sequential bold+italic preserves bold even if font lacks italic
        let monoBase = AppearanceTypography.uiFont(for: .mono, textStyle: .body)
        let boldItalic = AppearanceTypography.applyTraits(to: monoBase, bold: true, italic: true)
        XCTAssertTrue(boldItalic.fontDescriptor.symbolicTraits.contains(.traitBold))
    }
}
