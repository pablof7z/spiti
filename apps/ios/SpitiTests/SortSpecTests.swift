import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import XCTest
@testable import Spiti
@testable import SpitiCore

final class SortSpecTests: XCTestCase {

    // MARK: - Wire Compatibility & Round-Trip

    func testSingleAndCompoundSortSpecWireRoundTrip() throws {
        let single = SortSpec(key: .property("priority"), direction: .descending)
        let singleJSON = try JSONEncoder().encode(single)
        XCTAssertEqual(String(data: singleJSON, encoding: .utf8), "\"-property:priority\"")
        XCTAssertEqual(try JSONDecoder().decode(SortSpec.self, from: singleJSON), single)

        let compound = SortSpec(clauses: [
            SortClause(key: .property("mosaico:unanswered-questions"), direction: .descending),
            SortClause(key: .updatedAt, direction: .descending),
        ])
        let compoundJSON = try JSONEncoder().encode(compound)
        XCTAssertEqual(
            String(data: compoundJSON, encoding: .utf8),
            "[\"-property:mosaico:unanswered-questions\",\"-updatedAt\"]"
        )
        XCTAssertEqual(try JSONDecoder().decode(SortSpec.self, from: compoundJSON), compound)
    }

    func testLegacyFolderSettingsDecodeAndPreserveCompoundSort() {
        var legacyNode = SettingsNode()
        legacyNode.raw["sort"] = .string("-updated_at")
        XCTAssertEqual(legacyNode.folderSort, SortSpec(key: .updatedAt, direction: .descending))

        legacyNode.raw["sort"] = .string("alphabetical")
        XCTAssertEqual(legacyNode.folderSort, .defaultFolder)

        let compound = SortSpec(clauses: [
            SortClause(key: .property("priority"), direction: .ascending),
            SortClause(key: .title, direction: .ascending),
        ])
        legacyNode.folderSort = compound
        XCTAssertEqual(legacyNode.folderSort, compound)
        XCTAssertEqual(
            legacyNode.raw["sort"],
            .array([.string("property:priority"), .string("title")])
        )
    }

    // MARK: - Typed Comparison, NULLS LAST, Natural Collation, Total Order

    func testNullsLastMixedTypesAndNaturalCollation() {
        let items = [
            SortableItem(title: "Note 10", canonicalPath: "notes/note-10.md", resolvedProperties: ["priority": PropertyObservation(raw: "10", propertyType: .number, provider: .authored)]),
            SortableItem(title: "Note 2", canonicalPath: "notes/note-2.md", resolvedProperties: ["priority": PropertyObservation(raw: "2", propertyType: .number, provider: .authored)]),
            SortableItem(title: "Note Missing", canonicalPath: "notes/missing.md"),
            SortableItem(title: "Note Text", canonicalPath: "notes/text.md", resolvedProperties: ["priority": PropertyObservation(raw: "urgent", propertyType: .string, provider: .authored)]),
        ]

        // Ascending: numbers (2 < 10) < string ("urgent") < missing (NULLS LAST)
        let asc = SortSpec(key: .property("priority"), direction: .ascending)
        XCTAssertEqual(
            ItemSorter.sort(items, by: asc) { $0 }.map(\.title),
            ["Note 2", "Note 10", "Note Text", "Note Missing"]
        )

        // Descending: numbers (10 > 2) < string ("urgent") < missing (NULLS LAST regardless of direction)
        let desc = SortSpec(key: .property("priority"), direction: .descending)
        XCTAssertEqual(
            ItemSorter.sort(items, by: desc) { $0 }.map(\.title),
            ["Note 10", "Note 2", "Note Text", "Note Missing"]
        )

        // Natural numeric collation on title
        let byTitle = SortSpec(key: .title, direction: .ascending)
        let numbered = [
            SortableItem(title: "Note 10", canonicalPath: "b.md"),
            SortableItem(title: "Note 2", canonicalPath: "a.md"),
            SortableItem(title: "Note 1", canonicalPath: "c.md"),
        ]
        XCTAssertEqual(
            ItemSorter.sort(numbered, by: byTitle) { $0 }.map(\.title),
            ["Note 1", "Note 2", "Note 10"]
        )
    }

    func testTotalOrderUsesCanonicalPathTieBreaker() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            SortableItem(title: "Same", canonicalPath: "z/same.md", updatedAt: t),
            SortableItem(title: "Same", canonicalPath: "a/same.md", updatedAt: t),
            SortableItem(title: "Same", canonicalPath: "m/same.md", updatedAt: t),
        ]
        let sorted = ItemSorter.sort(items, by: .defaultRecent) { $0 }
        XCTAssertEqual(sorted.map(\.canonicalPath), ["a/same.md", "m/same.md", "z/same.md"])
    }

    // MARK: - Plugin Computed Properties & Degrade/Restore

    func testPluginComputedPropertySortDegradesWhenUnavailableAndRestores() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let t3 = Date(timeIntervalSince1970: 1_700_002_000)
        let files: [String: String] = [
            "work.md": "# Work\n",
            "work/alpha.md": "# Alpha\n",
            "work/beta.md": "# Beta\n",
            "work/gamma.md": "# Gamma\n",
        ]
        let updated: [String: Date] = [
            "work.md": t1,
            "work/alpha.md": t1,
            "work/beta.md": t3,
            "work/gamma.md": t2,
        ]
        let index = WorkspaceIndex.build(
            paths: Array(files.keys),
            textForPath: { files[$0] ?? "" },
            modifiedAtForPath: { updated[$0] ?? t1 }
        )
        let spec = SortSpec(clauses: [
            SortClause(key: .property("mosaico:unanswered-questions"), direction: .descending),
            SortClause(key: .updatedAt, direction: .descending),
        ])

        let observations = [
            "work/alpha.md": ["mosaico:unanswered-questions": PropertyObservation(raw: "true", propertyType: .boolean, provider: .plugin)]
        ]
        // Plugin enabled: alpha has unanswered questions -> floats to top; beta & gamma fall back to updatedAt desc
        let enabledCtx = ItemSortContext(
            roster: nil,
            resolvedPropertiesByPath: observations
        )
        let sidebarEnabled = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            textForPath: { files[$0] ?? "" },
            sortForDirectory: { dir in dir.lowercased() == "work" ? spec : .defaultFolder },
            sortContext: enabledCtx
        )
        XCTAssertEqual(
            sidebarEnabled.first?.children?.map(\.title),
            ["Alpha", "Beta", "Gamma"]
        )

        // Same spec through canonical Rust ViewEngine
        let view = WorkspaceView(id: "views/work.md", title: "Work", filter: FilterGroup(children: [.rule(FilterRule(field: .path, op: .startsWith, value: .string("work")))]), sort: spec)
        let viewEvalEnabled = try ViewEngineTestHelper.evaluate(
            files: files,
            view: view,
            options: ViewEngineBridge.EvalOptions(
                livePropertiesByPath: observations,
                availableLivePropertyKeys: ["mosaico:unanswered-questions"]
            )
        )
        XCTAssertEqual(viewEvalEnabled.entries.first?.title, "Alpha")
        XCTAssertEqual(Set(viewEvalEnabled.entries.map(\.title)), ["Alpha", "Beta", "Gamma"])

        // Plugin disabled: plugin property is missing -> NULLS LAST -> falls cleanly to secondary updatedAt desc
        let sidebarDisabled = WorkspaceSidebarTree.build(
            from: index.entries,
            pathCatalog: index.pathCatalog,
            textForPath: { files[$0] ?? "" },
            sortForDirectory: { dir in dir.lowercased() == "work" ? spec : .defaultFolder },
            sortContext: .empty
        )
        XCTAssertEqual(
            sidebarDisabled.first?.children?.map(\.title),
            ["Beta", "Gamma", "Alpha"]
        )

        // Folder directoryCards honors the exact same SortSpec
        let cardsEnabled = index.directoryCards(
            forDocumentPath: "work.md",
            sort: spec,
            sortContext: enabledCtx
        )
        XCTAssertEqual(cardsEnabled.map(\.title), ["Alpha", "Beta", "Gamma"])
    }

    // MARK: - Limit Serialization & ItemSorter Bounding

    func testSortSpecLimitWireAndJSONValueRoundTrip() throws {
        // Without limit: preserves legacy string and array encodings
        let unlimitedSingle = SortSpec(key: .updatedAt, direction: .descending)
        XCTAssertEqual(unlimitedSingle.toJSONValue(), .string("-updatedAt"))
        XCTAssertEqual(SortSpec(jsonValue: unlimitedSingle.toJSONValue(), strict: true), unlimitedSingle)

        // Single clause with limit encodes as object {"by": ..., "limit": ...}
        let limitedSingle = SortSpec(key: .updatedAt, direction: .descending, limit: 5)
        let singleData = try JSONEncoder().encode(limitedSingle)
        let singleObj = try XCTUnwrap(JSONSerialization.jsonObject(with: singleData) as? [String: Any])
        XCTAssertEqual(singleObj["by"] as? String, "-updatedAt")
        XCTAssertEqual(singleObj["limit"] as? Int, 5)
        XCTAssertEqual(try JSONDecoder().decode(SortSpec.self, from: singleData), limitedSingle)
        XCTAssertEqual(SortSpec(jsonValue: limitedSingle.toJSONValue(), strict: true), limitedSingle)

        // Compound clauses with limit
        let limitedCompound = SortSpec(
            clauses: [
                SortClause(key: .property("priority"), direction: .descending),
                SortClause(key: .title, direction: .ascending),
            ],
            limit: 3
        )
        let compoundData = try JSONEncoder().encode(limitedCompound)
        XCTAssertEqual(try JSONDecoder().decode(SortSpec.self, from: compoundData), limitedCompound)
        XCTAssertEqual(SortSpec(jsonValue: limitedCompound.toJSONValue(), strict: true), limitedCompound)

        // withPrimary / withSecondary preserve limit; withLimit normalizes <= 0 to 1 and nil to nil
        XCTAssertEqual(limitedSingle.withPrimary(.title).limit, 5)
        XCTAssertEqual(limitedSingle.withSecondary(SortClause(key: .title, direction: .ascending)).limit, 5)
        XCTAssertEqual(limitedSingle.withLimit(0).limit, 1)
        XCTAssertNil(limitedSingle.withLimit(nil).limit)

        // Invalid non-positive limits rejected at decode boundaries
        XCTAssertThrowsError(try JSONDecoder().decode(SortSpec.self, from: Data(#"{"by":"title","limit":0}"#.utf8)))
        XCTAssertNil(SortSpec(jsonValue: .object(["by": .string("title"), "limit": .number(0)]), strict: true))
        XCTAssertNil(SortSpec(jsonValue: .object(["by": .string("title"), "limit": .number(1.5)]), strict: true))
    }

    func testItemSorterRespectsLimitWithDeterministicTieBreaking() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            SortableItem(title: "Same", canonicalPath: "d/same.md", updatedAt: t),
            SortableItem(title: "Same", canonicalPath: "b/same.md", updatedAt: t),
            SortableItem(title: "Same", canonicalPath: "a/same.md", updatedAt: t),
            SortableItem(title: "Same", canonicalPath: "c/same.md", updatedAt: t),
        ]

        let topTwo = ItemSorter.sort(items, by: SortSpec.defaultRecent.withLimit(2)) { $0 }
        XCTAssertEqual(topTwo.map(\.canonicalPath), ["a/same.md", "b/same.md"])

        let zero = ItemSorter.sort(items, by: SortSpec(key: .updatedAt, direction: .descending, limit: 0)) { $0 }
        XCTAssertTrue(zero.isEmpty)

        let singleItemLimitOne = ItemSorter.sort([items[0]], by: SortSpec.defaultRecent.withLimit(1)) { $0 }
        XCTAssertEqual(singleItemLimitOne.map(\.canonicalPath), ["d/same.md"])

        let unlimited = ItemSorter.sort(items, by: .defaultRecent) { $0 }
        XCTAssertEqual(unlimited.count, 4)
    }

    func testShortSummaryAndAccessibilityDescriptionIncludeLimit() {
        let base = SortSpec(key: .updatedAt, direction: .descending)
        XCTAssertEqual(base.shortSummary, "Changed ↓")
        XCTAssertEqual(base.withLimit(10).shortSummary, "Changed ↓ · Top 10")
        XCTAssertEqual(base.withLimit(10).accessibilityDescription, "Last Changed, Newest First, limit 10")

        let titleLimited = SortSpec(key: .title, direction: .ascending, limit: 5)
        XCTAssertEqual(titleLimited.shortSummary, "A–Z · Top 5")
        XCTAssertEqual(titleLimited.withPrimary(.createdAt).limit, 5)
        XCTAssertEqual(titleLimited.withPrimary(.createdAt).shortSummary, "Created ↓ · Top 5")
    }
}
