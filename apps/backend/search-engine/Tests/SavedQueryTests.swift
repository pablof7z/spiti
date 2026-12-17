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

    func testEditableWindowUsesTheSameBoundsAsTheCLIAndReopensAsOneRule() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let texts = [
            "overdue.md": "---\ndue: 2026-12-13\n---\n# Overdue",
            "past.md": "---\ndue: 2026-12-02\n---\n# Past edge",
            "before.md": "---\ndue: 2026-12-01\n---\n# Outside past window",
            "today.md": "---\ndue: 2026-12-14\n---\n# Today",
            "next.md": "---\ndue: 2026-12-26\n---\n# Next edge",
            "after.md": "---\ndue: 2026-12-27\n---\n# Outside next window",
            "missing.md": "# No due date",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now })
        let context = SavedViewEvaluator.Context(index: index, textForPath: read, currentMemberID: nil, now: now, calendar: calendar)
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true

        let cases: [(RelativeDateWindow.Direction, Int, Set<String>)] = [
            (.past, 12, ["past.md", "overdue.md", "today.md"]),
            (.next, 12, ["today.md", "next.md"]),
            (.past, Int.max, ["before.md", "past.md", "overdue.md", "today.md"]),
            (.next, Int.max, ["today.md", "next.md", "after.md"]),
        ]
        for (direction, days, expected) in cases {
            let window = RelativeDateWindow(direction: direction, days: days)
            for op in [FilterOperator.equals, .notEquals] {
                let rule = FilterRule(field: .due, op: op, value: .date(.window(window)))
                let saved = SavedView(title: "Dates", filter: FilterGroup(children: [.rule(rule)]))
                let expectedPaths = op == .equals ? expected : Set(texts.keys).subtracting(expected)
                XCTAssertEqual(SavedViewEvaluator.evaluate(view: saved, context: context).matchingNotePaths, expectedPaths)
                let persisted = try JSONEncoder().encode(saved)
                let expression = try cli.decode(SavedView.self, from: persisted)
                XCTAssertEqual(SavedViewEvaluator.evaluate(view: expression, context: context).matchingNotePaths, expectedPaths)

                let reopened = try JSONDecoder().decode(SavedView.self, from: persisted)
                guard reopened.filter.children.count == 1, case .rule(let reopenedRule) = reopened.filter.children[0] else {
                    return XCTFail("Expected one editable date window")
                }
                XCTAssertEqual(reopenedRule.value, .date(.window(window)))
                XCTAssertEqual(reopenedRule.op, op)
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

    func testCanonicalMentionsQueryAndAssignedSeparation() throws {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        )
        let now = Date()
        let texts = [
            "plain.md": "# Plain\nhello, @Pablo",
            "assigned.md": "---\nAssigned to: \"[@Pablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# Assigned only",
            "email.md": "# Email\npablo@example.com",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now },
            roster: roster
        )
        let context = SavedViewEvaluator.Context(
            index: index,
            textForPath: read,
            currentMemberID: pabloID,
            roster: roster,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true

        let mentionsJSON = Data(#"{"viewAs":"notes","where":{"all":[["mentions","in",["current_user"]]]}}"#.utf8)
        let mentionsView = try cli.decode(SavedView.self, from: mentionsJSON)
        XCTAssertEqual(SavedViewEvaluator.evaluate(view: mentionsView, context: context).matchingNotePaths, Set(["plain.md"]))

        let assignedJSON = Data(#"{"viewAs":"notes","where":{"all":[["assigned","in",["current_user"]]]}}"#.utf8)
        let assignedView = try cli.decode(SavedView.self, from: assignedJSON)
        XCTAssertEqual(SavedViewEvaluator.evaluate(view: assignedView, context: context).matchingNotePaths, Set(["assigned.md"]))

        // Canonical `=` and `!=` operators on `mentions` must decode and evaluate cleanly.
        let eqJSON = Data(#"{"viewAs":"notes","where":["mentions","=","current_user"]}"#.utf8)
        let eqView = try cli.decode(SavedView.self, from: eqJSON)
        XCTAssertEqual(SavedViewEvaluator.evaluate(view: eqView, context: context).matchingNotePaths, Set(["plain.md"]))

        let neqJSON = Data(#"{"viewAs":"notes","where":["mentions","!=","current_user"]}"#.utf8)
        let neqView = try cli.decode(SavedView.self, from: neqJSON)
        XCTAssertEqual(SavedViewEvaluator.evaluate(view: neqView, context: context).matchingNotePaths, Set(["assigned.md", "email.md"]))
    }

    func testCanonicalArchivedModesAndRecursiveInheritance() throws {
        let now = Date()
        let texts = [
            "README.md": "---\narchived: true\n---\n# Home",
            "active.md": "# Active Note\nhello world",
            "projects/old/README.md": "---\narchived: true\n---\n# Old Project\nhello world",
            "projects/old/child.md": "# Old Child\nhello world",
            "projects/old-2.md": "# Old 2\nhello world",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now }
        )
        let context = SavedViewEvaluator.Context(
            index: index,
            textForPath: read,
            currentMemberID: nil,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true

        // Default (exclude) hides archived folder and its descendants, but keeps root README and sibling prefix.
        let defaultView = try cli.decode(SavedView.self, from: Data(#"{"viewAs":"notes","where":["text","contains","hello"]}"#.utf8))
        XCTAssertEqual(
            SavedViewEvaluator.evaluate(view: defaultView, context: context).matchingNotePaths,
            Set(["active.md", "projects/old-2.md"])
        )

        // Include returns both active and archived.
        let includeView = try cli.decode(SavedView.self, from: Data(#"{"viewAs":"notes","archived":"include","where":["text","contains","hello"]}"#.utf8))
        XCTAssertEqual(
            SavedViewEvaluator.evaluate(view: includeView, context: context).matchingNotePaths,
            Set(["active.md", "projects/old/readme.md", "projects/old/child.md", "projects/old-2.md"])
        )

        // Only returns archived items (direct and inherited) with (Archived) displayTitle.
        let onlyView = try cli.decode(SavedView.self, from: Data(#"{"viewAs":"notes","archived":"only"}"#.utf8))
        let onlyResult = SavedViewEvaluator.evaluate(view: onlyView, context: context)
        XCTAssertEqual(onlyResult.matchingNotePaths, Set(["projects/old/readme.md", "projects/old/child.md"]))
        XCTAssertTrue(onlyResult.entries.allSatisfy { $0.displayTitle.hasSuffix(" (Archived)") })

        // Invalid archived value fails canonical decode.
        XCTAssertThrowsError(try cli.decode(SavedView.self, from: Data(#"{"viewAs":"notes","archived":"invalid"}"#.utf8)))
    }

    func testPresenceAndLastPresenceFilters() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let texts: [String: String] = [
            "active.md": "# Active\n",
            "recent.md": "# Recent\n",
            "stale.md": "# Stale\n",
            "never.md": "# Never\n",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now }
        )
        let presenceByPath: [String: NotePresenceInfo] = [
            "active.md": NotePresenceInfo(activeCount: 1, lastSeenAt: now),
            "recent.md": NotePresenceInfo(activeCount: 0, lastSeenAt: now.addingTimeInterval(-180)),
            "stale.md": NotePresenceInfo(activeCount: 0, lastSeenAt: now.addingTimeInterval(-900)),
        ]
        let context = SavedViewEvaluator.Context(
            index: index,
            textForPath: read,
            currentMemberID: nil,
            presenceByPath: presenceByPath,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalSavedQuery] = true

        let activeNow = try cli.decode(SavedView.self, from: Data(#"{"viewAs":"notes","where":["presence","exists"]}"#.utf8))
        XCTAssertEqual(
            SavedViewEvaluator.evaluate(view: activeNow, context: context).matchingNotePaths,
            Set(["active.md"])
        )

        let pastFiveMinutes = try cli.decode(
            SavedView.self,
            from: Data(#"{"viewAs":"notes","where":["last_presence",">=",[5,"minutes","ago"]]}"#.utf8)
        )
        XCTAssertEqual(
            SavedViewEvaluator.evaluate(view: pastFiveMinutes, context: context).matchingNotePaths,
            Set(["active.md", "recent.md"])
        )
    }
}
