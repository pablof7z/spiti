import XCTest
@testable import HouseholdNotes

@MainActor
final class OutlineProjectionTests: XCTestCase {
    func testRecursiveThreeLevelInlineProjectionAndHeadingSuppression() {
        let files: [String: String] = [
            "README.md": "# Home\n* [child](child.md)",
            "child.md": "# child\n* [grandchild](child/grandchild.md)\n* grandchild2",
            "child/grandchild.md": "# grandchild\n* another level",
        ]

        let nodes = OutlineProjection.build(
            rootPath: "README.md",
            bodyForPath: { files[$0] ?? "" },
            isExpanded: { child, parent in
                (parent == "README.md" && child == "child.md")
                    || (parent == "child.md" && child == "child/grandchild.md")
            }
        )

        // Expected visible lines:
        // 0: # Home (README.md, depth 0)
        // 1: * [child](child.md) (README.md, depth 0, expanded)
        // 2: * [grandchild](child/grandchild.md) (child.md, depth 1, expanded; `# child` suppressed)
        // 3: * another level (child/grandchild.md, depth 2; `# grandchild` suppressed)
        // 4: * grandchild2 (child.md, depth 1)
        XCTAssertEqual(nodes.count, 5)
        XCTAssertEqual(nodes.map(\.block.displayText), ["Home", "child", "grandchild", "another level", "grandchild2"])
        XCTAssertEqual(nodes.map(\.ownerPath), ["README.md", "README.md", "child.md", "child/grandchild.md", "child.md"])
        XCTAssertEqual(nodes.map(\.visualDepth), [0, 0, 1, 2, 1])
        XCTAssertTrue(nodes[1].isExpanded)
        XCTAssertTrue(nodes[2].isExpanded)
        XCTAssertFalse(nodes[3].isExpanded)
    }

    func testCycleDetectionStopsInfiniteRecursion() {
        let files: [String: String] = [
            "a.md": "* [B](b.md)",
            "b.md": "* [A](a.md)",
        ]

        let nodes = OutlineProjection.build(
            rootPath: "a.md",
            bodyForPath: { files[$0] ?? "" },
            isExpanded: { _, _ in true }
        )

        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes[0].ownerPath, "a.md")
        XCTAssertTrue(nodes[0].isExpanded)
        XCTAssertFalse(nodes[0].isCycle)
        XCTAssertEqual(nodes[1].ownerPath, "b.md")
        XCTAssertTrue(nodes[1].isCycle)
        XCTAssertFalse(nodes[1].isExpanded)
    }

    func testExpandedEmptyChildEmitsVirtualPlaceholder() {
        let files: [String: String] = [
            "README.md": "* [Empty](empty.md)",
            "empty.md": "",
        ]

        let nodes = OutlineProjection.build(
            rootPath: "README.md",
            bodyForPath: { files[$0] ?? "" },
            isExpanded: { child, _ in child == "empty.md" }
        )

        XCTAssertEqual(nodes.count, 2)
        XCTAssertTrue(nodes[1].isVirtualEmptyChild)
        XCTAssertEqual(nodes[1].ownerPath, "empty.md")
        XCTAssertEqual(nodes[1].visualDepth, 1)
    }

    func testExpansionStateStorePersistsPerDeviceAndStaysIsolated() {
        let suiteA = "OutlineProjectionTests.A.\(UUID().uuidString)"
        let suiteB = "OutlineProjectionTests.B.\(UUID().uuidString)"
        guard let defaultsA = UserDefaults(suiteName: suiteA),
              let defaultsB = UserDefaults(suiteName: suiteB) else {
            XCTFail("Expected isolated UserDefaults suites")
            return
        }
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let storeA1 = ExpansionStateStore(defaults: defaultsA)
        XCTAssertFalse(storeA1.isExpanded(childPath: "child.md", in: "README.md"))
        XCTAssertTrue(storeA1.toggleExpanded(childPath: "child.md", in: "README.md"))
        XCTAssertTrue(storeA1.isExpanded(childPath: "child.md", in: "README.md"))

        // Reopen on same device -> persists
        let storeA2 = ExpansionStateStore(defaults: defaultsA)
        XCTAssertTrue(storeA2.isExpanded(childPath: "child.md", in: "README.md"))

        // Second device -> completely independent
        let storeB = ExpansionStateStore(defaults: defaultsB)
        XCTAssertFalse(storeB.isExpanded(childPath: "child.md", in: "README.md"))

        // Collapse persists
        XCTAssertFalse(storeA2.toggleExpanded(childPath: "child.md", in: "README.md"))
        let storeA3 = ExpansionStateStore(defaults: defaultsA)
        XCTAssertFalse(storeA3.isExpanded(childPath: "child.md", in: "README.md"))
    }

    func testOutlineDocumentProjectsMultiFileTextAndRoutesEditsToOwningFiles() {
        let files: [String: String] = [
            "README.md": "# Home\n* [child](child.md)\n* sibling",
            "child.md": "# child\n- [grandchild](child/grandchild.md)",
            "child/grandchild.md": "# grandchild\n- another level",
        ]
        let doc = OutlineDocument.build(
            rootPath: "README.md",
            bodyForPath: { files[$0] ?? "" },
            isExpanded: { child, parent in
                (parent == "README.md" && child == "child.md")
                    || (parent == "child.md" && child == "child/grandchild.md")
            }
        )

        XCTAssertTrue(doc.isMultiFile)
        XCTAssertEqual(
            doc.text,
            "# Home\n* [child](child.md)\n- [grandchild](child/grandchild.md)\n- another level\n* sibling"
        )
        XCTAssertEqual(doc.visibleOwnerPaths, ["README.md", "child.md", "child/grandchild.md"])

        // Edit inside grandchild -> only child/grandchild.md changes, suppressed `# grandchild` heading preserved!
        let grandchildRange = (doc.text as NSString).range(of: "another level")
        let grandchildEdits = doc.routeEdit(
            range: NSRange(location: NSMaxRange(grandchildRange), length: 0),
            replacement: "\n- second leaf",
            bodyForPath: { files[$0] ?? "" }
        )
        XCTAssertEqual(grandchildEdits.count, 1)
        XCTAssertEqual(grandchildEdits[0].path, "child/grandchild.md")
        XCTAssertEqual(grandchildEdits[0].newBody, "# grandchild\n- another level\n- second leaf")

        // Edit in README.md after expanded child -> only README.md changes!
        let siblingRange = (doc.text as NSString).range(of: "sibling")
        let readmeEdits = doc.routeEdit(
            range: NSRange(location: NSMaxRange(siblingRange), length: 0),
            replacement: " updated",
            bodyForPath: { files[$0] ?? "" }
        )
        XCTAssertEqual(readmeEdits.count, 1)
        XCTAssertEqual(readmeEdits[0].path, "README.md")
        XCTAssertEqual(readmeEdits[0].newBody, "# Home\n* [child](child.md)\n* sibling updated")
    }
}
