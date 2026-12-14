import Foundation
import XCTest
@testable import spiti_search_engine

final class SavedQueryTests: XCTestCase {
    func testStoredViewReencodesAsTheCLIQuerySchema() throws {
        let legacy = Data("""
        {
          "id": "move", "title": "Move", "viewAs": "todos", "todoLayout": "grouped",
          "sort": {"field":"due","direction":"descending"},
          "filter": {"id":"old-root","match":"all","children":[
            {"rule":{"_0":{"id":"old-priority","field":{"kind":"property","key":"Priority"},
              "op":"equals","value":{"string":{"_0":"High"}}}}},
            {"group":{"_0":{"id":"old-group","match":"any","children":[
              {"rule":{"_0":{"id":"old-due","field":"due","op":"notEquals",
                "value":{"date":{"_0":{"preset":{"_0":"next7Days"}}}}}}},
              {"rule":{"_0":{"id":"old-assignment","field":"assigned","op":"inList",
                "value":{"stringList":{"_0":["current_user","unassigned"]}}}}}
            ]}}}
          ]}
        }
        """.utf8)
        let stored = try JSONDecoder().decode(SavedView.self, from: legacy)
        let rewritten = try JSONEncoder().encode(stored)
        let text = try XCTUnwrap(String(data: rewritten, encoding: .utf8))
        XCTAssertFalse(text.contains("\"_0\""))
        XCTAssertFalse(text.contains("next7Days"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: rewritten) as? [String: Any])
        XCTAssertNil(json["filter"])
        XCTAssertNotNil(json["where"])
        XCTAssertEqual(json["sort"] as? String, "-due")

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true
        XCTAssertThrowsError(try cli.decode(SavedView.self, from: legacy))
        let view = try cli.decode(SavedView.self, from: rewritten)
        XCTAssertEqual(view.id, stored.id)
        XCTAssertEqual(view.title, stored.title)
        XCTAssertEqual(view.todoLayout, stored.todoLayout)
        XCTAssertEqual(view.sort, stored.sort)
        XCTAssertEqual(view.filter.ruleCount, 5)
        XCTAssertEqual(try cli.decode(SavedView.self, from: rewritten).filter, view.filter)

        guard case .group(let any) = view.filter.children.last,
              case .group(let outside) = any.children.first else {
            return XCTFail("Missing negated date range")
        }
        XCTAssertEqual(outside.match, .any)
        let operators = outside.children.compactMap { node -> FilterOperator? in
            if case .rule(let rule) = node { return rule.op }
            return nil
        }
        XCTAssertEqual(operators, [.isEmpty, .lessThan, .greaterThan])
    }

    func testDatePresetsKeepTheSameMatchesAfterEncoding() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let texts = [
            "before.md": "---\ndue: 2026-12-06\n---\n# Before",
            "past-edge.md": "---\ndue: 2026-12-07\n---\n# Past edge",
            "today.md": "---\ndue: 2026-12-14\n---\n# Today",
            "next-edge.md": "---\ndue: 2026-12-21\n---\n# Next edge",
            "after.md": "---\ndue: 2026-12-22\n---\n# After",
            "missing.md": "# No due date",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now })
        let context = SavedViewEvaluator.Context(index: index, textForPath: read, currentMemberID: nil, now: now, calendar: calendar)
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true
        for preset in DateFilterPreset.allCases {
            for op in [FilterOperator.equals, .notEquals] {
                let rule = FilterRule(field: .due, op: op, value: .date(.preset(preset)))
                let saved = SavedView(title: "Dates", filter: FilterGroup(children: [.rule(rule)]))
                let rewritten = try cli.decode(SavedView.self, from: JSONEncoder().encode(saved))
                XCTAssertEqual(SavedViewEvaluator.evaluate(view: saved, context: context).matchingNotePaths,
                               SavedViewEvaluator.evaluate(view: rewritten, context: context).matchingNotePaths,
                               "\(preset) \(op)")
            }
        }
    }

    func testOldRelativeStringsReadFromStorageAndRewriteToTuples() throws {
        let stored = Data("""
        {"id":"dates","title":"Dates","where":{"all":[["created_at",">=","today-12"],["due","<=","today+30"]]}}
        """.utf8)
        let view = try JSONDecoder().decode(SavedView.self, from: stored)
        let rewritten = try JSONEncoder().encode(view)
        let text = try XCTUnwrap(String(data: rewritten, encoding: .utf8))
        XCTAssertTrue(text.contains("[12,\"days\",\"ago\"]"))
        XCTAssertTrue(text.contains("[30,\"days\",\"in the future\"]"))
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true
        XCTAssertThrowsError(try cli.decode(SavedView.self, from: stored))
        XCTAssertNoThrow(try cli.decode(SavedView.self, from: rewritten))
    }
}
