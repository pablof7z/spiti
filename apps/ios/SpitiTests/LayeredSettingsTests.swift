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

        // 2. Shared "/" mono beats app-level personal serif (group-level settings are authoritative over app defaults)
        LayeredSettingsResolver.setAppFont(.serif, in: &local)
        let r2 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/notes/a", local: local, shared: shared)
        XCTAssertEqual(r2.value, .mono)
        XCTAssertEqual(r2.source, .sharedPath("/"))

        // 2b. When shared "/" is unset, app-level personal serif applies
        let r2b = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/notes/a", local: local, shared: [:])
        XCTAssertEqual(r2b.value, .serif)
        XCTAssertEqual(r2b.source, .appPersonal)

        // 3. Shared "/path1" explicit default overrides both shared "/" and app-level serif
        let r3 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/path3", local: local, shared: shared)
        XCTAssertEqual(r3.value, .default)
        XCTAssertEqual(r3.source, .sharedPath("/path1"))

        // 4. Stale personal per-path overrides do NOT shadow group-level shared settings
        LayeredSettingsResolver.setPersonalPathFont(.serif, groupKey: groupKey, path: "/path1/path2", local: &local, shared: shared)
        let r4 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/file", local: local, shared: shared)
        XCTAssertEqual(r4.value, .default)
        XCTAssertEqual(r4.source, .sharedPath("/path1"))

        // 5. Deeper shared "/path1/path2" overrides shallower shared "/path1"
        let sharedDeep: [String: SettingsNode] = [
            "/path1": node(font: .serif),
            "/path1/path2": node(font: .mono),
        ]
        let r5 = LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: "/path1/path2/file", local: local, shared: sharedDeep)
        XCTAssertEqual(r5.value, .mono)
        XCTAssertEqual(r5.source, .sharedPath("/path1/path2"))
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
        let athensTarget = LayeredSettingsResolver.target(forNotePath: "trips/athens.md", title: "Athens", in: .empty)
        XCTAssertFalse(athensTarget.isDirectory)
        XCTAssertEqual(athensTarget.scopePath, "/trips/athens")

        let write = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(.serif, target: athensTarget, shared: shared)
        XCTAssertEqual(write.directoryPath, "/trips")
        XCTAssertEqual(write.node?.child(named: "athens")?.appearanceFont, .serif)
        shared[write.directoryPath] = write.node

        let local = LocalSettingsDocument()
        // Affects athens.md AND athens/partenon.md, NOT sibling rome.md
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens.md", in: .empty), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens/partenon.md", in: .empty), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(groupKey: groupKey, path: LayeredSettingsResolver.scopePath(forNotePath: "trips/rome.md", in: .empty), local: local, shared: shared).value,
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

    func testHeadingFontAndFontSizeLayeredResolutionAndPruning() {
        var local = LocalSettingsDocument()
        var rootNode = SettingsNode()
        rootNode.appearanceFont = .serif
        rootNode.appearanceHeadingFont = .font(.custom("Georgia"))
        rootNode.appearanceFontSize = .large
        let shared: [String: SettingsNode] = ["/": rootNode]

        // Inherits body font, heading font, and font size from shared root
        let resolvedRoot = LayeredSettingsResolver.resolveAppearance(
            groupKey: groupKey,
            path: "/notes/a",
            local: local,
            shared: shared
        )
        XCTAssertEqual(resolvedRoot.bodyFont.value, .serif)
        XCTAssertEqual(resolvedRoot.headingFont.value, .font(.custom("Georgia")))
        XCTAssertEqual(resolvedRoot.fontSize.value, .large)
        XCTAssertEqual(resolvedRoot.effective.effectiveHeadingFont, .custom("Georgia"))

        // Override heading font back to Same as Body at /code (beats inherited Georgia)
        let codeTarget = SettingsPathTarget(scopePath: "/code", isDirectory: true, displayTitle: "/code")
        let sharedHeadingUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodeForHeadingFont(
            .sameAsBody,
            target: codeTarget,
            shared: shared
        )
        XCTAssertEqual(sharedHeadingUpdate.node?.appearanceHeadingFont, .sameAsBody)
        var sharedWithCode = shared
        sharedWithCode["/code"] = sharedHeadingUpdate.node
        let resolvedCode = LayeredSettingsResolver.resolveAppearance(
            groupKey: groupKey,
            path: "/code/spec",
            local: local,
            shared: sharedWithCode
        )
        XCTAssertEqual(resolvedCode.headingFont.value, .sameAsBody)
        XCTAssertEqual(resolvedCode.effective.effectiveHeadingFont, .serif)

        // Stale personal font size override at /code does not shadow shared group-level .large
        LayeredSettingsResolver.setPersonalPathFontSize(.extraLarge, groupKey: groupKey, path: "/code", local: &local, shared: sharedWithCode)
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFontSize(groupKey: groupKey, path: "/code/spec", local: local, shared: sharedWithCode).value,
            .large
        )

        // App-level heading font and font size persist and prune on default
        LayeredSettingsResolver.setAppHeadingFont(.font(.mono), in: &local)
        LayeredSettingsResolver.setAppFontSize(.small, in: &local)
        XCTAssertEqual(local.app.appearanceHeadingFont, .font(.mono))
        XCTAssertEqual(local.app.appearanceFontSize, .small)
        XCTAssertTrue(local.app.hasAppearanceOverrides)

        LayeredSettingsResolver.setAppHeadingFont(.sameAsBody, in: &local)
        XCTAssertNil(local.app.appearanceHeadingFont)
        XCTAssertEqual(local.app.appearanceFontSize, .small)

        LayeredSettingsResolver.setAppFontSize(.default, in: &local)
        XCTAssertNil(local.app.appearanceFontSize)
        XCTAssertFalse(local.app.hasAppearanceOverrides)
        XCTAssertTrue(local.app.isEmpty)
    }

    func testTypographyScalingAndHeadingFontResolution() {
        // Font sizes scale monotonically
        let sizes = FontSizeSetting.allCases.map {
            AppearanceTypography.scaledPointSize(for: .body, fontSize: $0)
        }
        for index in 1..<sizes.count {
            XCTAssertGreaterThan(sizes[index], sizes[index - 1])
        }

        // Heading font matches body when .sameAsBody, and uses heading family when specified
        let matchBody = AppearanceSettings(bodyFont: .mono, headingFont: .sameAsBody, fontSize: .default)
        let matchHeading = AppearanceTypography.headingUIFont(for: matchBody, level: 1)
        XCTAssertTrue(matchHeading.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))

        let distinctHeading = AppearanceSettings(bodyFont: .default, headingFont: .font(.mono), fontSize: .extraLarge)
        let distinctH1 = AppearanceTypography.headingUIFont(for: distinctHeading, level: 1)
        XCTAssertTrue(distinctH1.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        XCTAssertGreaterThan(distinctH1.pointSize, matchHeading.pointSize)
    }

    func testLocalSettingsDocumentGroupPruning() throws {
        let groupA = UUID()
        let groupB = UUID()
        var doc = LocalSettingsDocument()
        LayeredSettingsResolver.setPersonalPathFont(.serif, groupKey: groupA.uuidString, path: "/notes", local: &doc, shared: [:])
        LayeredSettingsResolver.setPersonalPathFont(.mono, groupKey: groupB.uuidString, path: "/notes", local: &doc, shared: [:])

        XCTAssertTrue(doc.pruneGroup(groupA))
        XCTAssertNil(doc.groupPaths[groupA.uuidString])
        XCTAssertNotNil(doc.groupPaths[groupB.uuidString])
        // Second prune for same group is a no-op
        XCTAssertFalse(doc.pruneGroup(groupA))
    }

    func testContentWidthParsingCodableDefaultsAndLayeredResolution() throws {
        // Parsing aliases and defaults
        XCTAssertEqual(ContentWidthSetting(rawValue: "narrow"), .narrow)
        XCTAssertEqual(ContentWidthSetting(rawValue: "default"), .default)
        XCTAssertEqual(ContentWidthSetting(rawValue: "standard"), .default)
        XCTAssertEqual(ContentWidthSetting(rawValue: "normal"), .default)
        XCTAssertEqual(ContentWidthSetting(rawValue: "medium"), .default)
        XCTAssertEqual(ContentWidthSetting(rawValue: "wide"), .wide)
        XCTAssertEqual(ContentWidthSetting(rawValue: "full"), .full)
        XCTAssertEqual(ContentWidthSetting(rawValue: "full_width"), .full)
        XCTAssertEqual(ContentWidthSetting(rawValue: "full-width"), .full)
        XCTAssertNil(ContentWidthSetting(rawValue: "huge"))

        XCTAssertEqual(ContentWidthSetting.narrow.maxWidth, 620)
        XCTAssertEqual(ContentWidthSetting.default.maxWidth, 760)
        XCTAssertEqual(ContentWidthSetting.wide.maxWidth, 960)
        XCTAssertNil(ContentWidthSetting.full.maxWidth)
        XCTAssertEqual(ContentWidthSetting.full.frameMaxWidth, .infinity)
        XCTAssertEqual(AppearanceSettings.default.contentWidth, .default)

        // Codable round-trip including alias decoding
        let encoded = try JSONEncoder().encode(ContentWidthSetting.wide)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"wide\"")
        let decoded = try JSONDecoder().decode(ContentWidthSetting.self, from: encoded)
        XCTAssertEqual(decoded, .wide)
        let decodedAlias = try JSONDecoder().decode(ContentWidthSetting.self, from: Data("\"full-width\"".utf8))
        XCTAssertEqual(decodedAlias, .full)

        // App-level setting, pruning on .default, and hasAppearanceOverrides
        var local = LocalSettingsDocument()
        XCTAssertFalse(local.app.hasAppearanceOverrides)
        LayeredSettingsResolver.setAppContentWidth(.wide, in: &local)
        XCTAssertEqual(local.app.appearanceContentWidth, .wide)
        XCTAssertTrue(local.app.hasAppearanceOverrides)
        XCTAssertEqual(
            LayeredSettingsResolver.resolveAppearance(groupKey: groupKey, path: "/notes/a", local: local, shared: [:]).effective.contentWidth,
            .wide
        )

        // Shared root overrides app-level default; deeper shared path overrides root
        var rootNode = SettingsNode()
        rootNode.appearanceContentWidth = .narrow
        var shared: [String: SettingsNode] = ["/": rootNode]
        XCTAssertEqual(
            LayeredSettingsResolver.resolveContentWidth(groupKey: groupKey, path: "/notes/a", local: local, shared: shared).value,
            .narrow
        )

        let docsTarget = SettingsPathTarget(scopePath: "/docs", isDirectory: true, displayTitle: "/docs")
        let fullUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodeForContentWidth(.full, target: docsTarget, shared: shared)
        XCTAssertEqual(fullUpdate.node?.appearanceContentWidth, .full)
        shared["/docs"] = fullUpdate.node
        XCTAssertEqual(
            LayeredSettingsResolver.resolveAppearance(groupKey: groupKey, path: "/docs/spec", local: local, shared: shared).effective.contentWidth,
            .full
        )

        // Personal path override stores when differing from inherited, prunes when matching inherited
        LayeredSettingsResolver.setPersonalPathContentWidth(.wide, groupKey: groupKey, path: "/docs", local: &local, shared: shared)
        XCTAssertEqual(local.groupPaths[groupKey]?["/docs"]?.appearanceContentWidth, .wide)
        LayeredSettingsResolver.setPersonalPathContentWidth(.full, groupKey: groupKey, path: "/docs", local: &local, shared: shared)
        XCTAssertNil(local.groupPaths[groupKey])

        // Setting shared /docs back to inherited (.narrow) prunes the node
        let prunedShared = LayeredSettingsResolver.updatedSharedDirectoryNodeForContentWidth(.narrow, target: docsTarget, shared: shared)
        XCTAssertNil(prunedShared.node)

        // Resetting app-level content width to .default prunes local.app
        LayeredSettingsResolver.setAppContentWidth(.default, in: &local)
        XCTAssertNil(local.app.appearanceContentWidth)
        XCTAssertFalse(local.app.hasAppearanceOverrides)
        XCTAssertTrue(local.app.isEmpty)
    }
}
