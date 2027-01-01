import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
@testable import Spiti
@testable import SpitiCore

final class LayeredSettingsTests: XCTestCase {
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
        let r1 = LayeredSettingsResolver.resolveFont(path: "/notes/a", local: local, shared: shared)
        XCTAssertEqual(r1.value, .mono)
        XCTAssertEqual(r1.source, .sharedPath("/"))

        // 2. Shared "/" mono beats app-level personal serif (group-level settings are authoritative over app defaults)
        LayeredSettingsResolver.setAppFont(.serif, in: &local)
        let r2 = LayeredSettingsResolver.resolveFont(path: "/notes/a", local: local, shared: shared)
        XCTAssertEqual(r2.value, .mono)
        XCTAssertEqual(r2.source, .sharedPath("/"))

        // 2b. When shared "/" is unset, app-level personal serif applies
        let r2b = LayeredSettingsResolver.resolveFont(path: "/notes/a", local: local, shared: [:])
        XCTAssertEqual(r2b.value, .serif)
        XCTAssertEqual(r2b.source, .appPersonal)

        // 3. Shared "/path1" explicit default overrides both shared "/" and app-level serif
        let r3 = LayeredSettingsResolver.resolveFont(path: "/path1/path2/path3", local: local, shared: shared)
        XCTAssertEqual(r3.value, .default)
        XCTAssertEqual(r3.source, .sharedPath("/path1"))

        // 4. Deeper shared "/path1/path2" overrides shallower shared "/path1"
        let sharedDeep: [String: SettingsNode] = [
            "/path1": node(font: .serif),
            "/path1/path2": node(font: .mono),
        ]
        let r4 = LayeredSettingsResolver.resolveFont(path: "/path1/path2/file", local: local, shared: sharedDeep)
        XCTAssertEqual(r4.value, .mono)
        XCTAssertEqual(r4.source, .sharedPath("/path1/path2"))
    }

    func testAutoPruningSharedOverridesAndClearingStaleParentChild() {
        var shared: [String: SettingsNode] = [
            "/path1": node(font: .serif)
        ]

        // Shared override at /path1/path2 = mono, preserving unknown `members` key, then back to serif -> font pruned, members kept!
        let target = SettingsPathTarget(scopePath: "/path1/path2", isDirectory: true, displayTitle: "/path1/path2")
        shared["/path1/path2"] = node(font: .mono, extra: ["members": .array([.string("pablo")])])
        let prunedWithUnknown = LayeredSettingsResolver.updatedSharedDirectoryNodesForFont(.serif, target: target, shared: shared)
        XCTAssertEqual(prunedWithUnknown.first?.directoryPath, "/path1/path2")
        XCTAssertNil(prunedWithUnknown.first?.node?.appearanceFont)
        XCTAssertEqual(prunedWithUnknown.first?.node?.raw["members"], .array([.string("pablo")]))

        // When no unknown keys exist, pruning returns nil node (deleting the `.settings.json` file)
        shared["/path1/path2"] = node(font: .mono)
        let prunedEmpty = LayeredSettingsResolver.updatedSharedDirectoryNodesForFont(.serif, target: target, shared: shared)
        XCTAssertNil(prunedEmpty.first?.node)

        // Writing a directory's own font also clears any stale parent children[stem] entry for font.
        var parentWithStaleChild = node(font: .serif)
        parentWithStaleChild.setChild(node(font: .mono), named: "path2")
        shared["/path1"] = parentWithStaleChild
        let clearedUpdates = LayeredSettingsResolver.updatedSharedDirectoryNodesForFont(.mono, target: target, shared: shared)
        XCTAssertEqual(clearedUpdates.count, 2)
        XCTAssertEqual(clearedUpdates[0].directoryPath, "/path1/path2")
        XCTAssertEqual(clearedUpdates[0].node?.appearanceFont, .mono)
        XCTAssertEqual(clearedUpdates[1].directoryPath, "/path1")
        XCTAssertNil(clearedUpdates[1].node?.child(named: "path2"))
    }

    func testNamedPageTargetsContainingDirectoryChildrenAndAffectsDescendants() {
        var shared: [String: SettingsNode] = [:]
        let athensTarget = LayeredSettingsResolver.target(forNotePath: "trips/athens.md", title: "Athens", in: .empty)
        XCTAssertFalse(athensTarget.isDirectory)
        XCTAssertEqual(athensTarget.scopePath, "/trips/athens")

        let write = LayeredSettingsResolver.updatedSharedDirectoryNodesForFont(.serif, target: athensTarget, shared: shared)[0]
        XCTAssertEqual(write.directoryPath, "/trips")
        XCTAssertEqual(write.node?.child(named: "athens")?.appearanceFont, .serif)
        shared[write.directoryPath] = write.node

        let local = LocalSettingsDocument()
        // Affects athens.md AND athens/partenon.md, NOT sibling rome.md
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens.md", in: .empty), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(path: LayeredSettingsResolver.scopePath(forNotePath: "trips/athens/partenon.md", in: .empty), local: local, shared: shared).value,
            .serif
        )
        XCTAssertEqual(
            LayeredSettingsResolver.resolveFont(path: LayeredSettingsResolver.scopePath(forNotePath: "trips/rome.md", in: .empty), local: local, shared: shared).value,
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
        let sharedHeadingUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodesForHeadingFont(
            .sameAsBody,
            target: codeTarget,
            shared: shared
        )[0]
        XCTAssertEqual(sharedHeadingUpdate.node?.appearanceHeadingFont, .sameAsBody)
        var sharedWithCode = shared
        sharedWithCode["/code"] = sharedHeadingUpdate.node
        let resolvedCode = LayeredSettingsResolver.resolveAppearance(
            path: "/code/spec",
            local: local,
            shared: sharedWithCode
        )
        XCTAssertEqual(resolvedCode.headingFont.value, .sameAsBody)
        XCTAssertEqual(resolvedCode.effective.effectiveHeadingFont, .serif)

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
            LayeredSettingsResolver.resolveAppearance(path: "/notes/a", local: local, shared: [:]).effective.contentWidth,
            .wide
        )

        // Shared root overrides app-level default; deeper shared path overrides root
        var rootNode = SettingsNode()
        rootNode.appearanceContentWidth = .narrow
        var shared: [String: SettingsNode] = ["/": rootNode]
        XCTAssertEqual(
            LayeredSettingsResolver.resolveContentWidth(path: "/notes/a", local: local, shared: shared).value,
            .narrow
        )

        let docsTarget = SettingsPathTarget(scopePath: "/docs", isDirectory: true, displayTitle: "/docs")
        let fullUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodesForContentWidth(.full, target: docsTarget, shared: shared)[0]
        XCTAssertEqual(fullUpdate.node?.appearanceContentWidth, .full)
        shared["/docs"] = fullUpdate.node
        XCTAssertEqual(
            LayeredSettingsResolver.resolveAppearance(path: "/docs/spec", local: local, shared: shared).effective.contentWidth,
            .full
        )

        // Setting shared /docs back to inherited (.narrow) prunes the node
        let prunedShared = LayeredSettingsResolver.updatedSharedDirectoryNodesForContentWidth(.narrow, target: docsTarget, shared: shared)[0]
        XCTAssertNil(prunedShared.node)

        // Resetting app-level content width to .default prunes local.app
        LayeredSettingsResolver.setAppContentWidth(.default, in: &local)
        XCTAssertNil(local.app.appearanceContentWidth)
        XCTAssertFalse(local.app.hasAppearanceOverrides)
        XCTAssertTrue(local.app.isEmpty)
    }
}
