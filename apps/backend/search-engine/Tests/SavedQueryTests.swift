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
        XCTAssertEqual(view.filter.ruleCount, 3)
        XCTAssertEqual(try cli.decode(SavedView.self, from: rewritten).filter, view.filter)

        guard case .group(let any) = view.filter.children.last,
              case .rule(let due) = any.children.first else {
            return XCTFail("Missing due rule in nested any group")
        }
        XCTAssertEqual(any.match, .any)
        XCTAssertEqual(due.op, .notEquals)
        XCTAssertEqual(due.value, .date(.preset(.next7Days)))
    }
}
