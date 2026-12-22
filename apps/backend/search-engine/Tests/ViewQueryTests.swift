import Foundation
import NotesPeer
import XCTest
@testable import spiti_search_engine

final class ViewQueryTests: XCTestCase {
    func testPropertyDateSummariesUseISOValuesInTheSearchPackage() {
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        let summaries: [ParsedPropertyValue] = [
            .date(isoDate: "2025-06-15", date: date),
            .datetime(isoDate: "2025-06-15T15:06:40Z", date: date, raw: "June 15"),
        ]
        XCTAssertEqual(
            summaries.map { PropertySchema.formattedSummaryValue($0, raw: "", roster: nil) },
            ["2025-06-15", "2025-06-15T15:06:40Z"]
        )
    }

    func testRelativePathBindingPrecedesCandidateSelection() throws {
        let texts = [
            "projects/spiti/work.md": "# Work",
            "projects/spiti/work/next.md": "# Next",
            "projects/spiti/workshop.md": "# Workshop",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in .distantPast })
        let context = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: read, currentMemberID: nil)
        let local = FilterRule(field: .path, op: .startsWith, value: .string("./work"))
        let view = WorkspaceView(title: "Work", filter: FilterGroup(children: [.group(FilterGroup(children: [.rule(local)]))]))
        let prepared = try ViewEvaluator.prepare(view, directory: CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(
            ViewEvaluator.evaluate(view: prepared, context: context).matchingNotePaths,
            ["projects/spiti/work.md", "projects/spiti/work/next.md"]
        )
        XCTAssertThrowsError(try ViewEvaluator.prepare(view, directory: nil))
    }

    func testDatePresetsKeepTheSameMatchesAfterEncoding() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let texts = [
            "before.md": "---\nInspection day: 2026-12-06\n---\n# Before",
            "past-edge.md": "---\nInspection day: 2026-12-07\n---\n# Past edge",
            "today.md": "---\nInspection day: 2026-12-14\n---\n# Today",
            "next-edge.md": "---\nInspection day: 2026-12-21\n---\n# Next edge",
            "after.md": "---\nInspection day: 2026-12-22\n---\n# After",
            "missing.md": "# No inspection day",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now })
        let context = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: read, currentMemberID: nil, now: now, calendar: calendar)
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true
        for preset in DateFilterPreset.allCases {
            for op in [FilterOperator.equals, .notEquals] {
                let rule = FilterRule(field: .property("Inspection day"), op: op, value: .date(.preset(preset)))
                let saved = WorkspaceView(title: "Dates", filter: FilterGroup(children: [.rule(rule)]))
                let rewritten = try cli.decode(WorkspaceView.self, from: JSONEncoder().encode(saved))
                XCTAssertEqual(ViewEvaluator.evaluate(view: saved, context: context).matchingNotePaths,
                               ViewEvaluator.evaluate(view: rewritten, context: context).matchingNotePaths,
                               "\(preset) \(op)")
            }
        }
    }

    func testEditableWindowUsesTheSameBoundsAsTheCLIAndReopensAsOneRule() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let texts = [
            "overdue.md": "---\nInspection day: 2026-12-13\n---\n# Overdue",
            "past.md": "---\nInspection day: 2026-12-02\n---\n# Past edge",
            "before.md": "---\nInspection day: 2026-12-01\n---\n# Outside past window",
            "today.md": "---\nInspection day: 2026-12-14\n---\n# Today",
            "next.md": "---\nInspection day: 2026-12-26\n---\n# Next edge",
            "after.md": "---\nInspection day: 2026-12-27\n---\n# Outside next window",
            "missing.md": "# No inspection day",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now })
        let context = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: read, currentMemberID: nil, now: now, calendar: calendar)
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true

        let cases: [(RelativeDateWindow.Direction, Int, Set<String>)] = [
            (.past, 12, ["past.md", "overdue.md", "today.md"]),
            (.next, 12, ["today.md", "next.md"]),
            (.past, Int.max, ["before.md", "past.md", "overdue.md", "today.md"]),
            (.next, Int.max, ["today.md", "next.md", "after.md"]),
        ]
        for (direction, days, expected) in cases {
            let window = RelativeDateWindow(direction: direction, days: days)
            for op in [FilterOperator.equals, .notEquals] {
                let rule = FilterRule(field: .property("Inspection day"), op: op, value: .date(.window(window)))
                let saved = WorkspaceView(title: "Dates", filter: FilterGroup(children: [.rule(rule)]))
                let expectedPaths = op == .equals ? expected : Set(texts.keys).subtracting(expected)
                XCTAssertEqual(ViewEvaluator.evaluate(view: saved, context: context).matchingNotePaths, expectedPaths)
                let persisted = try JSONEncoder().encode(saved)
                let expression = try cli.decode(WorkspaceView.self, from: persisted)
                XCTAssertEqual(ViewEvaluator.evaluate(view: expression, context: context).matchingNotePaths, expectedPaths)

                let reopened = try JSONDecoder().decode(WorkspaceView.self, from: persisted)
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
        {"id":"dates","title":"Dates","where":{"all":[["created_at",">=","today-12"],["property:Inspection day","<=","today+30"]]}}
        """.utf8)
        let view = try JSONDecoder().decode(WorkspaceView.self, from: stored)
        let rewritten = try JSONEncoder().encode(view)
        let text = try XCTUnwrap(String(data: rewritten, encoding: .utf8))
        XCTAssertTrue(text.contains("[12,\"days\",\"ago\"]"))
        XCTAssertTrue(text.contains("[30,\"days\",\"in the future\"]"))
        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true
        XCTAssertThrowsError(try cli.decode(WorkspaceView.self, from: stored))
        XCTAssertNoThrow(try cli.decode(WorkspaceView.self, from: rewritten))
    }

    func testCanonicalMentionsQueryAndMemberPropertySeparation() throws {
        let pabloID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true)]
        )
        let now = Date()
        let texts = [
            "plain.md": "# Plain\nhello, @Pablo",
            "review.md": "---\nReviewer: \"[@Pablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# Reviewer only",
            "email.md": "# Email\npablo@example.com",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now },
            roster: roster
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: read,
            currentMemberID: pabloID,
            roster: roster,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true

        let mentionsJSON = Data(#"{"viewAs":"notes","where":{"all":[["mentions","in",["current_user"]]]}}"#.utf8)
        let mentionsView = try cli.decode(WorkspaceView.self, from: mentionsJSON)
        XCTAssertEqual(ViewEvaluator.evaluate(view: mentionsView, context: context).matchingNotePaths, Set(["plain.md"]))

        let reviewerJSON = Data(#"{"viewAs":"notes","where":["property:Reviewer","in",["current_user"]]}"#.utf8)
        let reviewerView = try cli.decode(WorkspaceView.self, from: reviewerJSON)
        XCTAssertEqual(ViewEvaluator.evaluate(view: reviewerView, context: context).matchingNotePaths, Set(["review.md"]))

        // Canonical `=` and `!=` operators on `mentions` must decode and evaluate cleanly.
        let eqJSON = Data(#"{"viewAs":"notes","where":["mentions","=","current_user"]}"#.utf8)
        let eqView = try cli.decode(WorkspaceView.self, from: eqJSON)
        XCTAssertEqual(ViewEvaluator.evaluate(view: eqView, context: context).matchingNotePaths, Set(["plain.md"]))

        let neqJSON = Data(#"{"viewAs":"notes","where":["mentions","!=","current_user"]}"#.utf8)
        let neqView = try cli.decode(WorkspaceView.self, from: neqJSON)
        XCTAssertEqual(ViewEvaluator.evaluate(view: neqView, context: context).matchingNotePaths, Set(["review.md", "email.md"]))
    }

    func testNostrMemberMentionsUseTheSameIdentityForTokensAndLinks() throws {
        let npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
        let id = try XCTUnwrap(PropertySchema.memberID(npub))
        let member = HouseholdMember(id: id, name: "Member", detail: nil, active: true)
        let roster = HouseholdRoster(currentMemberID: id, members: [member])
        let texts = [
            "mention.md": "# Mention\n[@Member](household-member:\(npub))",
            "other.md": "# Other note",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in .distantPast },
            roster: roster
        )
        let context = ViewEvaluator.Context(index: index, textForPath: read, currentMemberID: id, roster: roster)
        for operand in ["me", npub] {
            let rule = FilterRule(field: .mentions, op: .equals, value: .string(operand))
            let view = WorkspaceView(title: "Mentions", filter: FilterGroup(children: [.rule(rule)]))
            XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, ["mention.md"])
        }
    }

    func testMemberPropertyAcceptsUnboundLabelsWithoutUsingAmbiguousOrEditableLabelsAsIdentity() {
        let current = HouseholdMember(id: UUID(), name: "Alex", detail: "Home", active: true)
        let other = HouseholdMember(id: UUID(), name: "Alex", detail: "Work", active: true)
        let roster = HouseholdRoster(currentMemberID: current.id, members: [current, other])
        let assignees = [
            "current.md": current.reference,
            "ambiguous.md": "Alex",
            "other.md": "[@dev-agent](\(HouseholdMember.memberDestination(for: other.id)))",
            "label-only.md": "dev-agent",
        ]
        let read: (String) -> String = { _ in "# Task" }
        let index = WorkspaceIndex.build(
            paths: assignees.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in .distantPast },
            roster: roster, resolvedPropertiesByPath: assignees.mapValues {
                ["assigned_to": PropertyObservation(raw: $0, propertyType: .entityMember, provider: .authored)]
            }
        )
        let context = ViewEvaluator.Context(
            index: index, textForPath: read, currentMemberID: current.id, roster: roster,
            currentMemberNames: [current.name]
        )
        let expected: [(String, Set<String>)] = [
            ("me", ["current.md"]), ("Alex", []),
            (other.choiceLabel(in: roster), ["other.md"]), ("dev-agent", ["label-only.md"]),
        ]
        for (person, paths) in expected {
            for op in [FilterOperator.equals, .notEquals] {
                let rule = FilterRule(field: .property("assigned_to"), op: op, value: .string(person))
                let view = WorkspaceView(title: "Assignees", filter: FilterGroup(children: [.rule(rule)]))
                let matches = op == .equals ? paths : Set(assignees.keys).subtracting(paths)
                XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, matches, person)
            }
        }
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let notes = try LocalNotes.open(path: directory.appendingPathComponent("workspace.sqlite").path)
        for (path, markdown) in texts {
            try notes.saveNote(path: path, markdown: markdown)
        }
        let visibility = try notes.fileVisibility()
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now },
            archiveAncestors: visibility.archiveAncestors,
            activePaths: Set(visibility.activePaths)
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: read,
            currentMemberID: nil,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true

        // Active discovery hides archived folder and its descendants, but keeps root README and sibling prefix.
        let defaultView = try cli.decode(WorkspaceView.self, from: Data(#"{"viewAs":"notes","where":["text","contains","hello"]}"#.utf8))
        XCTAssertEqual(
            ViewEvaluator.evaluate(view: defaultView, context: context).matchingNotePaths,
            Set(["active.md", "projects/old-2.md"])
        )

        for mode in ["include", "exclude", "only", "invalid"] {
            let retired = Data(#"{"viewAs":"notes","archived":"\#(mode)"}"#.utf8)
            XCTAssertThrowsError(try cli.decode(WorkspaceView.self, from: retired))
        }
    }

    func testTodoPropertyFiltersMatchLinkedOverridesAndMissingValues() {
        let now = Date()
        let texts = [
            "inherited.md": "---\nstate: pending\ntype: board\n---\n# Inherited\n- [ ] [Ready](ready.md)\n- [ ] Inherits pending\n",
            "mixed.md": "# Mixed\n- [ ] [Pending](pending.md)\n- [ ] [Ready](ready.md)\n- [ ] No state\n",
            "other.md": "---\nstate: pending\ntype: board\n---\n# Other\n- [ ] Still pending\n",
            "pending.md": "---\nstate: pending\ntype: board\n---\n# Pending\n",
            "ready.md": "---\nstate: ready\ntype: task\n---\n# Ready\n",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let registry = PropertyRegistry(typesByNormalizedKey: ["state": .string])
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now },
            propertyRegistry: registry
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations(registry: registry)),
            textForPath: read,
            currentMemberID: nil,
            propertyRegistry: registry,
            now: now
        )

        let stateReady = FilterRule(field: .property("state"), op: .equals, value: .string("ready"))
        let stateInReady = FilterRule(field: .property("state"), op: .inList, value: .stringList(["ready", "later"]))
        let stateEmpty = FilterRule(field: .property("state"), op: .isEmpty, value: .none)
        let stateNotPending = FilterRule(field: .property("state"), op: .notEquals, value: .string("pending"))
        let typeTask = FilterRule(field: .type, op: .equals, value: .string("task"))
        let typeNotBoard = FilterRule(field: .type, op: .notEquals, value: .string("board"))
        let cases: [(FilterRule, Set<String>, Int)] = [
            (stateReady, ["inherited.md", "mixed.md"], 2),
            (stateInReady, ["inherited.md", "mixed.md"], 2),
            (stateEmpty, ["mixed.md"], 1),
            (stateNotPending, ["inherited.md", "mixed.md"], 3),
            (typeTask, ["inherited.md", "mixed.md"], 2),
            (typeNotBoard, ["inherited.md", "mixed.md"], 3),
        ]
        for (rule, expectedPages, expectedItems) in cases {
            let view = WorkspaceView(title: "Tasks", filter: FilterGroup(children: [.rule(rule)]), viewAs: .todos)
            let result = ViewEvaluator.evaluate(view: view, context: context)
            XCTAssertEqual(result.matchingNotePaths, expectedPages, "\(rule.field) \(rule.op)")
            XCTAssertEqual(result.matchingCount, expectedItems, "\(rule.field) \(rule.op)")
        }

        for selectiveRule in [stateReady, stateInReady, typeTask] {
            let candidates = context.index.searchIndex.planTodoGroupCandidates(
                group: FilterGroup(children: [.rule(selectiveRule)]),
                context: context
            )
            XCTAssertEqual(candidates.count, 2, "\(selectiveRule.field) \(selectiveRule.op) should skip the unrelated Todo page")
        }

        // Notes return files whose own properties match.
        let notesFilter = FilterGroup(children: [.rule(stateReady)])
        let notes = WorkspaceView(title: "Notes", filter: notesFilter, viewAs: .notes)
        XCTAssertEqual(
            ViewEvaluator.evaluate(view: notes, context: context).matchingNotePaths,
            ["ready.md"]
        )
    }

    func testRegisteredPropertyPostingsUseEvaluatorCaseFolding() {
        let now = Date()
        let texts = [
            "street.md": "---\nState: Straße\ntype: Straße\n---\n# Street\n",
            "todo.md": "---\nstate: STRASSE\ntype: Straße\n---\n# Todos\n- [ ] [Street](street.md)\n- [ ] Walk the street\n",
            "other.md": "---\nstate: later\ntype: lane\n---\n# Other\n- [ ] Walk the lane\n",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let registry = PropertyRegistry(typesByNormalizedKey: ["state": .string])
        let index = WorkspaceIndex.build(
            paths: texts.keys.sorted(),
            textForPath: read,
            modifiedAtForPath: { _ in now },
            propertyRegistry: registry
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations(registry: registry)),
            textForPath: read,
            currentMemberID: nil,
            propertyRegistry: registry,
            now: now
        )

        let stateEquals = FilterGroup(children: [.rule(FilterRule(field: .property("state"), op: .equals, value: .string("strasse")))])
        let todos = WorkspaceView(title: "Todos", filter: stateEquals, viewAs: .todos)
        XCTAssertEqual(ViewEvaluator.evaluate(view: todos, context: context).matchingCount, 2)
        let groups = context.index.searchIndex.planTodoGroupCandidates(group: stateEquals, context: context)
        XCTAssertEqual(groups.count, 1, "A group's two spellings should share a posting")
        let notes = WorkspaceView(title: "Notes", filter: stateEquals)
        XCTAssertEqual(ViewEvaluator.evaluate(view: notes, context: context).matchingNotePaths, ["street.md", "todo.md"])

        let stateNotEquals = FilterGroup(children: [.rule(FilterRule(field: .property("state"), op: .notEquals, value: .string("strasse")))])
        let otherNotes = WorkspaceView(title: "Other notes", filter: stateNotEquals)
        XCTAssertEqual(ViewEvaluator.evaluate(view: otherNotes, context: context).matchingNotePaths, ["other.md"])

        // Custom types use the same textual equality as the property filter.
        let typeEquals = FilterGroup(children: [.rule(FilterRule(field: .type, op: .equals, value: .string("strasse")))])
        let matchingType = WorkspaceView(title: "Street type", filter: typeEquals)
        XCTAssertEqual(ViewEvaluator.evaluate(view: matchingType, context: context).matchingNotePaths, ["street.md", "todo.md"])
        let typeNotEquals = FilterGroup(children: [.rule(FilterRule(field: .type, op: .notEquals, value: .string("strasse")))])
        let otherTypes = WorkspaceView(title: "Other types", filter: typeNotEquals)
        XCTAssertEqual(ViewEvaluator.evaluate(view: otherTypes, context: context).matchingNotePaths, ["other.md"])
    }

    func testBuiltinTypeFiltersUseGroupWideKinds() {
        let now = Date()
        let texts = [
            "contact.md": "---\ntype: contact\n---\n# Contact\n- [ ] [Task](task.md)\n",
            "note.md": "# Note\n- [ ] A task\n",
            "task.md": "---\ntype: task\n---\n# Task\n",
            "date.md": "---\ndue: 2026-12-20\n---\n# Date\n",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now })
        let context = ViewEvaluator.Context(index: index.withResolvedProperties(index.fixtureObservations()), textForPath: read, currentMemberID: nil, now: now)

        let cases: [(ViewPresentation, FilterOperator, String, Set<String>)] = [
            (.todos, .equals, "todo", ["contact.md", "note.md"]),
            (.todos, .notEquals, "contact", ["note.md"]),
            (.todos, .equals, "task", ["contact.md"]),
            (.calendar, .equals, "calendar", ["date.md"]),
        ]
        for (presentation, op, type, paths) in cases {
            let rule = FilterRule(field: .type, op: op, value: .string(type))
            let view = WorkspaceView(title: "Type filter", filter: FilterGroup(children: [.rule(rule)]), viewAs: presentation)
            XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, paths, "\(presentation) \(op) \(type)")
        }
    }

    func testPropertyEqualityKeepsContextualAndInferredMatches() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let literalID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        let now = Date()
        let texts = [
            "member.md": "---\nowner: \"[@Harper](household-member:\(id.uuidString.lowercased()))\"\n---\n# Member\n",
            "literal.md": "---\nowner: \(literalID)\n---\n# Literal\n",
            "number.md": "---\nestimate: 5\n---\n# Number\n",
            "text.md": "---\nestimate: late\n---\n# Text\n",
        ]
        let read: (String) -> String = { texts[$0] ?? "" }
        let registry = PropertyRegistry(typesByNormalizedKey: ["owner": .string])
        let index = WorkspaceIndex.build(paths: texts.keys.sorted(), textForPath: read, modifiedAtForPath: { _ in now }, propertyRegistry: registry)
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations(registry: registry)), textForPath: read, currentMemberID: id, currentMemberNames: ["Harper"], propertyRegistry: registry, now: now
        )

        let cases: [(String, String, Set<String>)] = [
            ("owner", "CURRENT_USER", ["member.md"]),
            ("owner", literalID, ["literal.md"]),
            ("estimate", "5", ["number.md"]),
            ("estimate", "ready", []),
        ]
        for (key, operand, paths) in cases {
            let rule = FilterRule(field: .property(key), op: .equals, value: .string(operand))
            let view = WorkspaceView(title: "Property filter", filter: FilterGroup(children: [.rule(rule)]))
            XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, paths, "\(key) = \(operand)")
        }
    }

    func testResolvedCreatorMatchesCurrentMemberByIdentity() throws {
        let local = try XCTUnwrap(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        let other = try XCTUnwrap(UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"))
        let roster = HouseholdRoster(currentMemberID: local, members: [
            HouseholdMember(id: local, name: "Alex", detail: "Local", active: true),
            HouseholdMember(id: other, name: "Alex", detail: "Remote", active: true)
        ])
        let text: (String) -> String = { path in
            let body = path == "other.md" ? "- [ ] [Local note](local.md)\n" : ""
            return "---\ncreated_by: Alex\n---\n# Note\n\n" + body
        }
        let properties = [
            "local.md": ["created_by": PropertyObservation(raw: HouseholdMember.memberDestination(for: local), propertyType: .entityMember, provider: .history)],
            "other.md": ["created_by": PropertyObservation(raw: HouseholdMember.memberDestination(for: other), propertyType: .entityMember, provider: .history)],
            "unknown.md": [:]
        ]
        let index = WorkspaceIndex.build(
            paths: properties.keys.sorted(),
            textForPath: text,
            modifiedAtForPath: { _ in .distantPast },
            createdAtForPath: { path in Date(timeIntervalSince1970: path == "other.md" ? 200 : 100) }
        )
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(properties),
            textForPath: text,
            currentMemberID: local,
            roster: roster,
            currentMemberNames: ["Alex"]
        )
        let creator = FilterRule(field: .property("created_by"), op: .equals, value: .string("me"))
        let newest = WorkspaceView(
            title: "Newest",
            filter: FilterGroup(children: [.rule(creator)]),
            sort: SortSpec(clauses: [SortClause(key: .createdAt, direction: .descending)], limit: 1)
        )
        XCTAssertEqual(ViewEvaluator.evaluate(view: newest, context: context).entries.map(\.path), ["local.md"])

        let cases: [(String, Set<String>)] = [
            ("me", ["local.md"]),
            (other.uuidString, ["other.md"]),
            ("Alex", []),
            ("Alex (Remote)", ["other.md"])
        ]
        for (operand, expected) in cases {
            let rule = FilterRule(field: .property("created_by"), op: .equals, value: .string(operand))
            let view = WorkspaceView(title: "Creator", filter: FilterGroup(children: [.rule(rule)]))
            XCTAssertEqual(ViewEvaluator.evaluate(view: view, context: context).matchingNotePaths, expected, operand)
        }
    }

    func testCanonicalSortRejectsMisspelledLimits() {
        let decoder = JSONDecoder()
        decoder.userInfo[.requireCanonicalViewQuery] = true
        XCTAssertThrowsError(try decoder.decode(SortSpec.self, from: Data(#"{"by":"-createdAt","limt":1}"#.utf8)))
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
        let context = ViewEvaluator.Context(
            index: index.withResolvedProperties(index.fixtureObservations()),
            textForPath: read,
            currentMemberID: nil,
            presenceByPath: presenceByPath,
            now: now
        )

        let cli = JSONDecoder()
        cli.userInfo[.requireCanonicalViewQuery] = true

        let activeNow = try cli.decode(WorkspaceView.self, from: Data(#"{"viewAs":"notes","where":["presence","exists"]}"#.utf8))
        XCTAssertEqual(
            ViewEvaluator.evaluate(view: activeNow, context: context).matchingNotePaths,
            Set(["active.md"])
        )

        let pastFiveMinutes = try cli.decode(
            WorkspaceView.self,
            from: Data(#"{"viewAs":"notes","where":["last_presence",">=",[5,"minutes","ago"]]}"#.utf8)
        )
        XCTAssertEqual(
            ViewEvaluator.evaluate(view: pastFiveMinutes, context: context).matchingNotePaths,
            Set(["active.md", "recent.md"])
        )
    }
}

extension WorkspaceIndex {
    func withResolvedProperties(_ rows: [String: [String: PropertyObservation]]) -> WorkspaceIndex {
        WorkspaceIndex(
            entries: entries, allTags: allTags, contactTags: contactTags, todos: todos,
            calendar: calendar, allPropertyKeys: allPropertyKeys, summaryPropertyKeys: summaryPropertyKeys,
            pathCatalog: pathCatalog, resolvedPropertiesByPath: rows
        )
    }

    func fixtureObservations(registry: PropertyRegistry = .empty) -> [String: [String: PropertyObservation]] {
        Dictionary(uniqueKeysWithValues: entries.map { entry in
            let observations = entry.frontmatterProperties.map { key, raw in
                let type = registry.resolvedType(forKey: key, sampleRawValue: raw)
                return (PropertySchema.normalizeKey(key), PropertyObservation(raw: raw, propertyType: type.ffi, provider: .authored))
            }
            return (entry.path, Dictionary(observations, uniquingKeysWith: { first, _ in first }))
        })
    }
}
