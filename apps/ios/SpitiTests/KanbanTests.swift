import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class KanbanTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-kanban-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func mountInWindow<V: View>(_ view: V, size: CGSize = CGSize(width: 420, height: 840)) -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        host.view.layoutIfNeeded()
        return (window, host)
    }

    private func collectSubviews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var found: [T] = []
        if let typed = root as? T {
            found.append(typed)
        }
        for child in root.subviews {
            found.append(contentsOf: collectSubviews(of: type, in: child))
        }
        return found
    }

    // MARK: - Domain & Evaluation Tests

    func testFizzyDefaultsPlacementAndMaybeToggle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("a.md", text: "---\nstatus: not-now\n---\n# Parked\n")
        store.edit("b.md", text: "# Untriaged Idea\n")
        store.edit("c.md", text: "---\nstatus: done\n---\n# Shipped\n")

        var view = WorkspaceView(title: "Board", viewAs: .kanban)
        let resOn = store.evaluateView(view)
        let boardOn = try XCTUnwrap(resOn.kanbanBoard)
        XCTAssertEqual(boardOn.buckets.map(\.title), ["Not Now", "Maybe?", "Done"])
        XCTAssertEqual(boardOn.buckets[0].startsFolded, true)
        XCTAssertEqual(boardOn.buckets[1].startsFolded, false)
        XCTAssertEqual(boardOn.buckets[1].isCatchAll, true)
        XCTAssertEqual(boardOn.buckets[2].startsFolded, true)
        XCTAssertEqual(boardOn.buckets[0].entries.map(\.path), ["a.md"])
        XCTAssertEqual(boardOn.buckets[1].entries.map(\.path), ["b.md"])
        XCTAssertEqual(boardOn.buckets[2].entries.map(\.path), ["c.md"])
        XCTAssertEqual(resOn.matchingCount, 3)

        // Removing the fallback column omits unmatched notes from board without modifying disk.
        var config = view.effectiveKanbanConfig
        config.columns.removeAll { $0.isFallback }
        view.kanbanConfig = config
        let resOff = store.evaluateView(view)
        let boardOff = try XCTUnwrap(resOff.kanbanBoard)
        XCTAssertEqual(boardOff.buckets.map(\.title), ["Not Now", "Done"])
        XCTAssertEqual(resOff.matchingCount, 2)
        XCTAssertEqual(store.text(for: "b.md"), "# Untriaged Idea\n")
    }

    func testMultiRuleFirstMatchWinsAndMoveWriteBack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        try store.setPropertyType(.entityMember, forKey: "assigned_to")

        store.edit(
            "projects/spiti/card1.md",
            text: """
            ---
            assigned_to: Pablo
            priority: high
            ---
            # Kanban Board #dev

            Keep this body intact.
            """
        )
        store.edit(
            "projects/spiti/card2.md",
            text: """
            ---
            status: research
            ---
            # Investigate Sync #dev
            """
        )
        store.edit(
            "projects/spiti/card3.md",
            text: """
            ---
            assigned_to: dev-agent
            status: implement
            ---
            # Build Feature #dev
            """
        )

        let col1 = KanbanColumn(
            id: "col-pablo",
            title: "Pablo",
            color: .blue,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))])
        )
        let col2 = KanbanColumn(
            id: "col-research",
            title: "Research",
            color: .orange,
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("assigned_to"), op: .isEmpty, value: .none)),
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("research")))
            ])
        )
        let col3 = KanbanColumn(
            id: "col-implement",
            title: "Implement",
            color: .purple,
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("assigned_to"), op: .equals, value: .string("dev-agent"))),
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("implement")))
            ])
        )

        let filter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti"))),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["dev"])))
            ]
        )
        let view = WorkspaceView(
            title: "Spiti Dev",
            filter: filter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2, col3, .defaultFallback()])
        )

        let initial = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-pablo" })?.entries.map { $0.path }, ["projects/spiti/card1.md"])
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-research" })?.entries.map { $0.path }, ["projects/spiti/card2.md"])
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-implement" })?.entries.map { $0.path }, ["projects/spiti/card3.md"])

        // Move card1 from Pablo -> Research: removes assignee, sets status: research, preserves priority & body.
        let outcome1 = store.applyKanbanMove(path: "projects/spiti/card1.md", to: col2, in: view)
        XCTAssertEqual(outcome1, WorkspaceStore.KanbanMoveOutcome.moved)
        let afterMove1 = NoteDocument(store.text(for: "projects/spiti/card1.md"))
        XCTAssertNil(afterMove1.propertyValue(forKey: "assigned_to"))
        XCTAssertEqual(afterMove1.propertyValue(forKey: "status"), "research")
        XCTAssertEqual(afterMove1.propertyValue(forKey: "priority"), "high")
        XCTAssertTrue(store.text(for: "projects/spiti/card1.md").contains("Keep this body intact."))

        // Move card1 back to Pablo: sets assignee, leaves status: research untouched.
        let outcome2 = store.applyKanbanMove(path: "projects/spiti/card1.md", to: col1, in: view)
        XCTAssertEqual(outcome2, WorkspaceStore.KanbanMoveOutcome.moved)
        let afterMove2 = NoteDocument(store.text(for: "projects/spiti/card1.md"))
        XCTAssertEqual(afterMove2.propertyValue(forKey: "assigned_to"), "Pablo")
        XCTAssertEqual(afterMove2.propertyValue(forKey: "status"), "research")
    }

    func testEarlierColumnFirstMatchOverlapDetectedOnMove() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        try store.setPropertyType(.entityMember, forKey: "assigned_to")
        store.edit("overlap.md", text: "---\nassigned_to: Pablo\n---\n# Overlap Card\n")

        let col1 = KanbanColumn(
            id: "col-pablo",
            title: "Pablo",
            color: .blue,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))])
        )
        // Column 2 does NOT clear assigned_to, so card still matches Column 1 first!
        let col2 = KanbanColumn(
            id: "col-research",
            title: "Research",
            color: .orange,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("research")))])
        )
        let view = WorkspaceView(
            title: "Overlap",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2])
        )

        let outcome = store.applyKanbanMove(path: "overlap.md", to: col2, in: view)
        XCTAssertEqual(outcome, .movedButMatchedEarlierColumn(actualColumnTitle: "Pablo"))
        XCTAssertEqual(NoteDocument(store.text(for: "overlap.md")).propertyValue(forKey: "status"), "research")
    }

    func testViewKanbanCodableRoundTripAndLegacyDecode() throws {
        let customConfig = KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: "c1",
                    title: "Triage",
                    color: .orange,
                    startsFolded: false,
                    filter: FilterGroup(children: [
                        .rule(FilterRule(id: "r1", field: .property("assigned_to"), op: .isEmpty, value: .none)),
                        .rule(FilterRule(id: "r2", field: .property("status"), op: .equals, value: .string("triage")))
                    ])
                )
            ]
        )
        let view = WorkspaceView(id: "v-kanban", title: "Dev Board", viewAs: .kanban, kanbanConfig: customConfig)
        let data = try JSONEncoder().encode(view)
        let decoded = try JSONDecoder().decode(WorkspaceView.self, from: data)
        XCTAssertEqual(decoded.viewAs, .kanban)
        XCTAssertEqual(decoded.kanbanConfig, customConfig)

        // Legacy view JSON without kanbanConfig decodes cleanly.
        let legacyJSON = #"{"id":"v-old","title":"Old","viewAs":"notes"}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(WorkspaceView.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.viewAs, .notes)
        XCTAssertNil(legacyDecoded.kanbanConfig)
        XCTAssertEqual(legacyDecoded.effectiveKanbanConfig, .fizzyDefaults)
    }

    func testKanbanBoardConfigFoldMutationAndFallbackColumn() throws {
        var config = KanbanBoardConfig.fizzyDefaults
        XCTAssertEqual(config.columns.count, 3)
        XCTAssertTrue(config.columns[0].startsFolded)
        XCTAssertTrue(config.columns[1].isFallback)
        XCTAssertFalse(config.columns[1].startsFolded)
        XCTAssertTrue(config.columns[1].isValid)
        XCTAssertTrue(config.columns[2].startsFolded)

        // Folding Maybe? and unfolding Not Now updates config cleanly.
        config.setColumnFolded(true, forBucketID: KanbanBoardConfig.maybeColumnID)
        config.setColumnFolded(false, forBucketID: KanbanBoardConfig.defaultNotNowID)
        XCTAssertFalse(config.columns[0].startsFolded)
        XCTAssertTrue(config.columns[1].startsFolded)
        XCTAssertTrue(config.columns[2].startsFolded)

        // Codable round-trip preserves fallback column and fold state.
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(KanbanBoardConfig.self, from: encoded)
        XCTAssertEqual(decoded, config)
        XCTAssertTrue(decoded.columns[1].isFallback)
        XCTAssertTrue(decoded.columns[1].startsFolded)

        // Custom-named, reordered fallback column captures unmatched notes in its chosen position.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("idea.md", text: "# Untriaged\n")
        store.edit("done.md", text: "---\nstatus: done\n---\n# Shipped\n")
        let customFallback = KanbanColumn(id: "inbox", title: "Inbox", color: .purple, startsFolded: true, isFallback: true)
        let doneCol = KanbanColumn(id: "done", title: "Done", color: .green, startsFolded: false, filter: FilterGroup(children: [
            .rule(FilterRule(field: .property("status"), op: .equals, value: .string("done")))
        ]))
        let view = WorkspaceView(title: "Board", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [doneCol, customFallback]))
        let board = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        XCTAssertEqual(board.buckets.map(\.title), ["Done", "Inbox"])
        XCTAssertEqual(board.buckets[1].entries.map(\.path), ["idea.md"])
        XCTAssertTrue(board.buckets[1].isCatchAll)
        XCTAssertTrue(board.buckets[1].startsFolded)
        XCTAssertNil(board.buckets[1].column)
    }

    func testPersistKanbanConfigSurvivesReloadForViewNote() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        // Standalone view note.
        let viewPath = "views/work-board.md"
        let baseView = WorkspaceView(id: viewPath, title: "Work Board", viewAs: .kanban, kanbanConfig: .fizzyDefaults)
        try store.saveViewNote(baseView, at: viewPath)

        var updatedConfig = KanbanBoardConfig.fizzyDefaults
        updatedConfig.setColumnFolded(false, forBucketID: KanbanBoardConfig.defaultDoneID)
        updatedConfig.setColumnFolded(true, forBucketID: KanbanBoardConfig.maybeColumnID)

        try ViewDetailView.persistKanbanConfig(
            updatedConfig,
            for: viewPath,
            store: store,
            sync: sync
        )

        let reloadedView = try XCTUnwrap(store.view(at: viewPath))
        XCTAssertEqual(reloadedView.effectiveKanbanConfig, updatedConfig)
        XCTAssertTrue(reloadedView.effectiveKanbanConfig.columns[1].startsFolded)
        XCTAssertFalse(reloadedView.effectiveKanbanConfig.columns[2].startsFolded)
    }

    private func collectAccessibilityElements(in root: Any, visited: inout Set<ObjectIdentifier>) -> [NSObject] {
        guard let obj = root as? NSObject else { return [] }
        let oid = ObjectIdentifier(obj)
        guard visited.insert(oid).inserted else { return [] }
        var result: [NSObject] = [obj]
        if let elements = obj.accessibilityElements {
            for el in elements {
                result.append(contentsOf: collectAccessibilityElements(in: el, visited: &visited))
            }
        }
        let count = obj.accessibilityElementCount()
        if count != NSNotFound && count > 0 {
            for idx in 0..<count {
                if let el = obj.accessibilityElement(at: idx) {
                    result.append(contentsOf: collectAccessibilityElements(in: el, visited: &visited))
                }
            }
        }
        if let view = obj as? UIView {
            for sub in view.subviews {
                result.append(contentsOf: collectAccessibilityElements(in: sub, visited: &visited))
            }
        }
        return result
    }

    func testInvalidStoredViewRendersNativeUnavailableState() throws {
        let directory = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkspaceStore(rootDirectory: directory)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let path = "views/invalid.md"
        store.edit(path, text: "---\ntype: view\n---\n# Invalid query\n\n```spiti-view\n{\"where\":[\"text\",\"contains\"]}\n```\n")
        guard case .invalidDefinition(let message) = store.resolveView(at: path) else {
            return XCTFail("Expected a query diagnostic")
        }
        let detail = ViewDetailView(
            store: store, sync: sync, path: path,
            onOpenPage: { _ in }, onOpenSubNote: nil, onJumpToHome: {},
            onOpenTagSearch: { _ in }, onOpenTreeSheet: nil
        )
        let (window, host) = mountInWindow(detail)
        defer { window.isHidden = true }

        var views = [try XCTUnwrap(host.view)]
        var native: UIContentUnavailableView?
        while let view = views.popLast() {
            if let unavailable = view as? UIContentUnavailableView {
                native = unavailable
                break
            }
            views.append(contentsOf: view.subviews)
        }
        let unavailable = try XCTUnwrap(native)
        let configuration = try XCTUnwrap(unavailable.configuration as? UIContentUnavailableConfiguration)
        XCTAssertEqual(configuration.text, "Invalid View")
        XCTAssertEqual(configuration.secondaryText, message)
    }

    func testCompactBoardSectionHeadersMountInteractiveExpandCollapseButtons() throws {
        let (board, columns) = sampleBoardResult()
        var toggled: [(String, Bool)] = []
        let view = KanbanCompactBoardView(
            board: board,
            explicitColumns: columns,
            editableTitle: nil,
            showsFilterBar: false,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            onToggleColumnFolded: { id, folded in toggled.append((id, folded)) },
            interaction: .constant(KanbanBoardInteractionState()),
            filterBar: { EmptyView() }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        let rootView = try XCTUnwrap(host.view)
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: rootView)
        // 3 column header rows (including the 2 folded columns) + 1 expanded card row.
        XCTAssertGreaterThanOrEqual(cells.count, 4, "KanbanCompactBoardView must mount interactive header rows for all columns (including folded ones) plus expanded cards")

        var visited = Set<ObjectIdentifier>()
        let allElements = collectAccessibilityElements(in: rootView, visited: &visited)
        if let target = allElements.first(where: { $0.accessibilityLabel == "Not Now, 0 cards, collapsed" }) {
            XCTAssertTrue(target.accessibilityTraits.contains(.button), "Compact column header toggle must have .button accessibility trait")
            XCTAssertTrue(target.accessibilityActivate(), "Activating compact column header toggle must succeed")
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            XCTAssertEqual(toggled.first?.0, "not-now")
            XCTAssertEqual(toggled.first?.1, false)
        } else {
            // On headless iOS Simulator unit tests without VoiceOver active, verify interactive gesture views are mounted inside the cells.
            let interactiveSubviews = cells.flatMap { cell in
                collectSubviews(of: UIView.self, in: cell.contentView).filter { !($0.gestureRecognizers ?? []).isEmpty }
            }
            XCTAssertFalse(interactiveSubviews.isEmpty, "KanbanCompactBoardView header rows must mount interactive tap handlers")
        }
    }

    func testBodyMentionsDoNotHijackAssigneeRulesAndNonAssigneeCurrentUserUsesOwnProperty() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let pabloID = UUID()

        store.edit(
            "unassigned_mention.md",
            text: "---\nstatus: research\n---\n# Mentioned\nPing [@Pablo](household-member:\(pabloID.uuidString.lowercased()))\n"
        )
        store.edit(
            "assigned_eleni_mention.md",
            text: "---\nassigned_to: Eleni\nstatus: research\n---\n# Eleni Task\nCC [@Pablo](household-member:\(pabloID.uuidString.lowercased()))\n"
        )
        store.edit(
            "snake_uuid.md",
            text: "---\nassigned_to: \"[@OldPablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# Renamed Member\n"
        )
        store.edit(
            "wrong_reviewer.md",
            text: "---\nassigned_to: \"[@Pablo](household-member:\(pabloID.uuidString.lowercased()))\"\nreviewer: Eleni\n---\n# Wrong Reviewer\n"
        )
        store.edit(
            "uuid_reviewer.md",
            text: "---\nreviewer: \"[@OldPablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# UUID Reviewer\n"
        )

        let evalOptions = ViewEngineBridge.EvalOptions(
            currentMemberIDOverride: pabloID,
            currentMemberNamesOverride: ["pablo"]
        )
        let colPablo = KanbanColumn(id: "pablo", title: "Pablo", filter: FilterGroup(children: [.rule(FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))]))
        let colResearch = KanbanColumn(
            id: "research",
            title: "Research",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("assigned_to"), op: .isEmpty, value: .none)),
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("research")))
            ])
        )
        let view = WorkspaceView(
            title: "Mentions Isolation",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [colPablo, colResearch, .defaultFallback()])
        )
        let board = try XCTUnwrap(ViewEngineBridge.evaluateView(notes: store.notes, view: view, options: evalOptions).kanbanBoard)
        XCTAssertEqual(board.buckets.first(where: { $0.id == "pablo" })?.entries.map(\.path).sorted(), ["snake_uuid.md", "wrong_reviewer.md"])
        XCTAssertEqual(board.buckets.first(where: { $0.id == "research" })?.entries.map(\.path), ["unassigned_mention.md"])

        let reviewerCol = KanbanColumn(
            id: "reviewer",
            title: "Reviewer",
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("reviewer"), op: .equals, value: .string(ViewAssigneeToken.currentUser)))])
        )
        let reviewerView = WorkspaceView(
            title: "Reviewer Isolation",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [reviewerCol, .defaultFallback()])
        )
        let reviewerBoard = try XCTUnwrap(ViewEngineBridge.evaluateView(notes: store.notes, view: reviewerView, options: evalOptions).kanbanBoard)
        XCTAssertEqual(reviewerBoard.buckets.first(where: { $0.id == "reviewer" })?.entries.map(\.path), ["uuid_reviewer.md"])
    }

    func testDuplicateAssigneeAliasCleanupReservedKeysAndDueClear() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        store.edit("dup.md", text: "---\nAssigned to: Pablo\nassigned_to: Pablo\n---\n# Dup Assignee\n")
        store.edit("due_note.md", text: "---\ndue: 2026-05-01\n---\n# Due Note\n")

        let colPablo = KanbanColumn(id: "pablo", title: "Pablo", filter: FilterGroup(children: [.rule(FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))]))
        let colImpl = KanbanColumn(
            id: "impl",
            title: "Implement",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("assigned_to"), op: .equals, value: .string("dev-agent"))),
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("implement")))
            ])
        )
        let view = WorkspaceView(title: "Dup", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colPablo, colImpl, .defaultFallback()]))
        XCTAssertEqual(store.applyKanbanMove(path: "dup.md", to: colImpl, in: view), .moved)
        let updatedDup = NoteDocument(store.text(for: "dup.md"))
        XCTAssertEqual(updatedDup.propertyValue(forKey: "assigned_to"), "dev-agent")

        // Clearing date property succeeds cleanly.
        let colNoDue = KanbanColumn(id: "no-due", title: "No Due", filter: FilterGroup(children: [.rule(FilterRule(field: .property("due"), op: .isEmpty, value: .none))]))
        let dueView = WorkspaceView(title: "Due", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colNoDue, .defaultFallback()]))
        XCTAssertEqual(store.applyKanbanMove(path: "due_note.md", to: colNoDue, in: dueView), .moved)
        XCTAssertNil(NoteDocument(store.text(for: "due_note.md")).propertyValue(forKey: "due"))

        // Invalid / non-writable reserved keys produce no write actions.
        let colBadKey = KanbanColumn(id: "bad", title: "Bad", filter: FilterGroup(children: [.rule(FilterRule(field: .property("bad:key"), op: .equals, value: .string("x")))]))
        let colReserved = KanbanColumn(id: "res", title: "Res", filter: FilterGroup(children: [.rule(FilterRule(field: .property("pinned"), op: .isEmpty, value: .none))]))
        XCTAssertTrue(colBadKey.extractWriteActions().isEmpty)
        XCTAssertTrue(colReserved.extractWriteActions().isEmpty)
    }

    func testSidebarSummaryCacheInvalidatesOnProfileChangeAndStickyRetentionResetsOnKanbanConfigChange() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("pablo.md", text: "---\nassigned_to: Pablo\n---\n# Pablo Card\n")
        store.edit("untriaged.md", text: "# Untriaged\n")

        let colMine = KanbanColumn(id: "mine", title: "Mine", filter: FilterGroup(children: [.rule(FilterRule(field: .property("assigned_to"), op: .inList, value: .stringList([ViewAssigneeToken.currentUser])))]))
        let view = WorkspaceView(
            id: "views/mine.md",
            title: "Mine",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [colMine])
        )
        try store.saveViewNote(view, at: view.id)
        try store.setPinned(true, path: view.id, in: .default)
        XCTAssertEqual(store.pinnedViewSummariesByPath[view.id.lowercased()]?.matchingCount, 0)

        try store.setProfile(displayName: "Pablo", avatarData: nil)
        XCTAssertEqual(store.pinnedViewSummariesByPath[view.id.lowercased()]?.matchingCount, 1)

        // Sticky retention resets when fallback column is removed.
        var retention = ViewStickyRetention()
        let withMaybe = WorkspaceView(id: "v-maybe", title: "Maybe", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colMine, .defaultFallback()]))
        let evalOn = store.evaluateView(withMaybe)
        let keyOn = ViewStickyRetention.ResetKey(viewID: withMaybe.id, filter: withMaybe.filter, viewAs: .kanban, kanbanConfig: withMaybe.effectiveKanbanConfig)
        retention.sync(with: evalOn, key: keyOn)

        var withoutMaybe = withMaybe
        withoutMaybe.kanbanConfig = KanbanBoardConfig(columns: [])
        let keyOff = ViewStickyRetention.ResetKey(viewID: withoutMaybe.id, filter: withoutMaybe.filter, viewAs: .kanban, kanbanConfig: withoutMaybe.effectiveKanbanConfig)
        let evalOff = store.evaluateView(withoutMaybe, stickyRetention: retention.input(for: keyOff))
        let resolvedOff = ViewStickyRetention.Resolved(evaluation: evalOff)
        XCTAssertTrue(resolvedOff.isEmpty(for: .kanban))
    }

    func testMoveOverwritingExistingCustomPropertyAndRejectingNonExistentPath() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("task.md", text: "---\nstatus: not-now\n---\n# Existing Status Task\n")

        let view = WorkspaceView(title: "Board", viewAs: .kanban)
        let doneCol = try XCTUnwrap(view.effectiveKanbanConfig.columns.first(where: { $0.id == "done" }))

        // Overwriting existing custom property key (status: not-now -> status: done) must succeed.
        XCTAssertEqual(store.applyKanbanMove(path: "task.md", to: doneCol, in: view), .moved)
        XCTAssertEqual(NoteDocument(store.text(for: "task.md")).propertyValue(forKey: "status"), "done")

        // Moving a non-existent note path must fail and never create a ghost file on disk.
        XCTAssertFalse(store.exists("ghost.md"))
        let ghostOutcome = store.applyKanbanMove(path: "ghost.md", to: doneCol, in: view)
        if case .failed = ghostOutcome {
            // expected
        } else {
            XCTFail("Expected .failed for non-existent path, got \(ghostOutcome)")
        }
        XCTAssertFalse(store.exists("ghost.md"))
    }

    func testKanbanAssigneeLabelIgnoresBodyMentionsAndStripsMemberLinkMarkup() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let pabloID = UUID()
        store.edit("body_mention_only.md", text: "# Unassigned\nCC [@Pablo](household-member:\(pabloID.uuidString.lowercased()))\n")
        store.edit("linked_assignee.md", text: "---\nassigned_to: \"[@Pablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# Assigned\n")

        let bodyOnly = try XCTUnwrap(store.index.entries.first(where: { $0.path == "body_mention_only.md" }))
        let linked = try XCTUnwrap(store.index.entries.first(where: { $0.path == "linked_assignee.md" }))

        XCTAssertNil(ViewResultsView<EmptyView>.kanbanAssigneeLabel(for: bodyOnly, roster: nil))
        XCTAssertEqual(ViewResultsView<EmptyView>.kanbanAssigneeLabel(for: linked, roster: nil), "Pablo")
    }

    // MARK: - Positive Runtime UIKit Hierarchy Tests

    private func sampleBoardResult() -> (KanbanBoardResult, [KanbanColumn]) {
        let entry = WorkspaceEntrySummary(
            path: "projects/spiti/card.md",
            title: "Sample Kanban Card",
            preview: "Short description preview",
            updatedAt: Date(),
            tags: ["dev"],
            documentKind: .note,
            directoryLabel: "projects/spiti",
            icon: nil,
            isPinned: false
        )
        let columns = KanbanBoardConfig.fizzyDefaults.columns.filter { !$0.isFallback }
        let buckets = [
            KanbanColumnBucket(id: "not-now", column: columns[0], title: "Not Now", color: .slate, isCatchAll: false, startsFolded: true, entries: []),
            KanbanColumnBucket(id: KanbanBoardConfig.maybeColumnID, column: nil, title: "Maybe?", color: .indigo, isCatchAll: true, startsFolded: false, entries: [entry]),
            KanbanColumnBucket(id: "done", column: columns[1], title: "Done", color: .green, isCatchAll: false, startsFolded: true, entries: [])
        ]
        return (KanbanBoardResult(buckets: buckets, totalVisibleCount: 1), columns)
    }

    func testViewKanbanToolbarMountsNativeMenu() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let view = WorkspaceView(id: "views/kanban-nav-test.md", title: "Kanban Nav", viewAs: .kanban)
        try store.saveViewNote(view, at: view.id)

        let root = NavigationStack {
            ViewDetailView(
                store: store,
                sync: sync,
                path: view.id,
                onOpenPage: { _ in },
                onOpenSubNote: nil,
                onJumpToHome: {},
                onOpenTagSearch: { _ in },
                onOpenTreeSheet: nil
            )
        }
        let (window, host) = mountInWindow(root, size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        let navBars = collectSubviews(of: UINavigationBar.self, in: host.view)
        XCTAssertFalse(navBars.isEmpty, "ViewDetailView with Kanban presentation must mount a real UINavigationBar")
        let allBarItems = navBars.flatMap { bar in
            let top = bar.topItem
            let direct = (top?.rightBarButtonItems ?? []) + (top?.leftBarButtonItems ?? [])
            let grouped = (top?.trailingItemGroups ?? []).flatMap(\.barButtonItems)
                + (top?.leadingItemGroups ?? []).flatMap(\.barButtonItems)
            return direct + grouped
        }
        let navControls = navBars.flatMap { collectSubviews(of: UIControl.self, in: $0) }
        XCTAssertFalse(allBarItems.isEmpty && navControls.isEmpty, "Kanban ViewDetailView must populate native toolbar controls on UINavigationBar")
    }

    func testCompactBoardMountsRealUICollectionViewAndCells() {
        let (board, columns) = sampleBoardResult()
        let view = KanbanCompactBoardView(
            board: board,
            explicitColumns: columns,
            editableTitle: nil,
            showsFilterBar: false,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            interaction: .constant(KanbanBoardInteractionState()),
            filterBar: { EmptyView() }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        let collectionViews = collectSubviews(of: UICollectionView.self, in: host.view)
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(collectionViews.isEmpty, "KanbanCompactBoardView must mount a real UICollectionView")
        XCTAssertFalse(cells.isEmpty, "KanbanCompactBoardView must mount real UICollectionViewListCell rows")
    }

    func testWideBoardMountsRealScrollViewAndColumnCollectionViews() {
        let (board, columns) = sampleBoardResult()
        let view = KanbanWideBoardView(
            board: board,
            explicitColumns: columns,
            editableTitle: nil,
            showsFilterBar: false,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            interaction: .constant(KanbanBoardInteractionState()),
            filterBar: { EmptyView() }
        )
        let (window, host) = mountInWindow(view, size: CGSize(width: 1024, height: 768))
        defer { window.isHidden = true }

        let scrollViews = collectSubviews(of: UIScrollView.self, in: host.view)
        let collectionViews = collectSubviews(of: UICollectionView.self, in: host.view)
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(scrollViews.isEmpty, "KanbanWideBoardView must mount a real UIScrollView")
        XCTAssertFalse(collectionViews.isEmpty, "Expanded columns in KanbanWideBoardView must mount real UICollectionView lists")
        XCTAssertFalse(cells.isEmpty, "Expanded columns must mount real UICollectionViewListCell card rows")
    }

    func testColumnsEditorMountsRealNavigationAndCollectionView() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sheet = KanbanColumnsEditorSheet(store: store, config: .fizzyDefaults) { _ in }
        let (window, host) = mountInWindow(sheet, size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        let navBars = collectSubviews(of: UINavigationBar.self, in: host.view)
        let collectionViews = collectSubviews(of: UICollectionView.self, in: host.view)
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(navBars.isEmpty, "KanbanColumnsEditorSheet must mount a real UINavigationBar")
        XCTAssertFalse(collectionViews.isEmpty, "KanbanColumnsEditorSheet must mount a real UICollectionView")
        XCTAssertFalse(cells.isEmpty, "KanbanColumnsEditorSheet must mount real UICollectionViewListCell rows")
    }

    func testColumnRuleEditorMountsSharedFilterBuilderControls() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        struct RuleEditorHost: View {
            let store: WorkspaceStore
            @State var column = KanbanColumn(
                id: "col-edit",
                title: "Research",
                color: .orange,
                startsFolded: false,
                filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("research")))])
            )
            var body: some View {
                NavigationStack {
                    KanbanColumnRuleEditorView(store: store, column: $column)
                }
            }
        }
        let (window, host) = mountInWindow(RuleEditorHost(store: store), size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView Form must mount a real UICollectionView")
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(cells.isEmpty, "KanbanColumnRuleEditorView Form must mount real UICollectionViewListCell rows")
        XCTAssertFalse(collectSubviews(of: UITextField.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount real UITextField controls")
        #if !targetEnvironment(macCatalyst)
        XCTAssertFalse(collectSubviews(of: UISwitch.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount a real UISwitch for Start Folded Toggle")
        #endif
        XCTAssertTrue(
            collectSubviews(of: UISegmentedControl.self, in: host.view).isEmpty,
            "KanbanColumnRuleEditorView must reuse ViewFilterEditor rows instead of the legacy segmented KanbanRuleRowEditor"
        )
    }

    func testEmptyBoardStatesMountRealContentUnavailableAndPreserveTitleAndFilters() {
        let editableTitle = ViewInlineTitle(title: .constant("My Kanban"), emoji: nil, onEditIcon: {})
        let emptyNoColumns = KanbanBoardView(
            board: .empty,
            explicitColumns: [],
            editableTitle: editableTitle,
            showsFilterBar: true,
            hasActiveFilters: false,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            onEditColumns: {},
            onEditFilters: {},
            filterBar: { TextField("Filter", text: .constant("dev")) }
        )
        let (w1, h1) = mountInWindow(emptyNoColumns, size: CGSize(width: 430, height: 840))
        defer { w1.isHidden = true }
        XCTAssertGreaterThanOrEqual(collectSubviews(of: UITextField.self, in: h1.view).count, 2, "Zero-columns ContentUnavailableView state must preserve editableTitle and filterBar")
        XCTAssertTrue(collectSubviews(of: UICollectionView.self, in: h1.view).isEmpty, "Zero-columns state should render ContentUnavailableView rather than a board list")

        let emptyNoNotes = KanbanBoardView(
            board: KanbanBoardResult(
                buckets: [
                    KanbanColumnBucket(id: KanbanBoardConfig.maybeColumnID, column: nil, title: "Maybe?", color: .indigo, isCatchAll: true, startsFolded: false, entries: [])
                ],
                totalVisibleCount: 0
            ),
            explicitColumns: [],
            editableTitle: editableTitle,
            showsFilterBar: true,
            hasActiveFilters: true,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            onEditColumns: {},
            onEditFilters: {},
            filterBar: { TextField("Filter", text: .constant("dev")) }
        )
        let (w2, h2) = mountInWindow(emptyNoNotes, size: CGSize(width: 430, height: 840))
        defer { w2.isHidden = true }
        XCTAssertGreaterThanOrEqual(collectSubviews(of: UITextField.self, in: h2.view).count, 2, "Empty-board ContentUnavailableView state must preserve editableTitle and filterBar")
        XCTAssertTrue(collectSubviews(of: UICollectionView.self, in: h2.view).isEmpty, "Empty-board state should render ContentUnavailableView rather than a board list")
    }

    func testKanbanColumnValidatorFlagsUnreachableExtendedInboxAndResolvesBranchDefaults() {
        let inboxCol = KanbanColumn(
            id: "inbox",
            title: "Inbox",
            color: .purple,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .isEmpty, value: .none))])
        )
        let planningCol = KanbanColumn(
            id: "planning",
            title: "Planning",
            color: .indigo,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("planning")))])
        )

        // Global Work Board: path not in [/archive] AND (path under /inbox OR property:status exists)
        let globalFilter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .path, op: .notInList, value: .stringList(["/archive"]))),
                .group(FilterGroup(
                    match: .any,
                    children: [
                        .rule(FilterRule(field: .path, op: .startsWith, value: .string("/inbox"))),
                        .rule(FilterRule(field: .property("status"), op: .exists, value: .none))
                    ]
                ))
            ]
        )

        // On global Work Board, BOTH Inbox and Planning are satisfiable
        XCTAssertNil(KanbanColumnValidator.validate(column: inboxCol, against: globalFilter))
        XCTAssertNil(KanbanColumnValidator.validate(column: planningCol, against: globalFilter))

        let globalView = WorkspaceView(
            id: "views/work-board.md",
            title: "Work Board",
            filter: globalFilter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [inboxCol, planningCol])
        )
        // Creating a card in global Inbox MUST target `inbox` folder via the satisfiable OR branch
        let globalInboxDefaults = ViewCreationDefaults.compute(from: globalView, column: inboxCol)
        XCTAssertEqual(globalInboxDefaults.folderPath, "inbox")
        XCTAssertTrue(globalInboxDefaults.properties.isEmpty)

        // Creating a card in global Planning MUST NOT force `inbox` folder
        let globalPlanningDefaults = ViewCreationDefaults.compute(from: globalView, column: planningCol)
        XCTAssertEqual(globalPlanningDefaults.folderPath, "")
        XCTAssertEqual(globalPlanningDefaults.properties.first?.key, "status")
        XCTAssertEqual(globalPlanningDefaults.properties.first?.value, "planning")

        // Extended Spiti+ Work Board: globalFilter AND (path under projects/spiti)
        let spitiFilter = FilterGroup(
            match: .all,
            children: [
                .group(globalFilter),
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("projects/spiti")))
            ]
        )
        // Inbox (status is empty) is now UNREACHABLE because projects/spiti and /inbox are disjoint
        let inboxIssue = KanbanColumnValidator.validate(column: inboxCol, against: spitiFilter)
        XCTAssertNotNil(inboxIssue)
        XCTAssertTrue(inboxIssue?.contains("status") == true || inboxIssue?.contains("inbox") == true)

        // Planning (status = planning) remains satisfiable and targets projects/spiti
        XCTAssertNil(KanbanColumnValidator.validate(column: planningCol, against: spitiFilter))
        let spitiView = WorkspaceView(
            id: "projects/spiti.md#view:board",
            title: "Work Board",
            filter: spitiFilter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [inboxCol, planningCol])
        )
        let spitiPlanningDefaults = ViewCreationDefaults.compute(from: spitiView, column: planningCol)
        XCTAssertEqual(spitiPlanningDefaults.folderPath, "projects/spiti")
        XCTAssertEqual(spitiPlanningDefaults.properties.first?.value, "planning")

        // Internal column conflict (status = planning AND status = done)
        let contradictoryCol = KanbanColumn(
            id: "broken",
            title: "Broken",
            color: .red,
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("planning"))),
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("done")))
            ])
        )
        XCTAssertNotNil(KanbanColumnValidator.validate(column: contradictoryCol, against: FilterGroup()))

        // Direct property conflict (view requires status = done, column requires status = planning)
        let doneOnlyFilter = FilterGroup(
            match: .all,
            children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("done")))]
        )
        XCTAssertNotNil(KanbanColumnValidator.validate(column: planningCol, against: doneOnlyFilter))
    }

    // MARK: - Nested Child Notes Modes & Per-Column Child Property Tests

    func testChildNotesModesSeparateHiddenGroupedAndMovePreservesChildren() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("path1/feature1.md", text: "---\nstatus: column1\n---\n# Feature 1\nTop-level feature\n")
        store.edit("path1/feature1/task1.md", text: "---\nstatus: column1\nphase: design\n---\n# Task 1\n")
        store.edit("path1/feature1/task1/subitem1.md", text: "---\nstatus: column3\n---\n# Subitem 1\n")
        store.edit("path1/feature1/task2.md", text: "---\nstatus: column2\nphase: build\n---\n# Task 2\n")
        store.edit("path1/feature1/task3.md", text: "# Task 3\nNo status helper doc\n")

        let col1 = KanbanColumn(
            id: "col1",
            title: "Column 1",
            color: .blue,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("column1")))]),
            childPropertyKey: "status"
        )
        let col2 = KanbanColumn(
            id: "col2",
            title: "Column 2",
            color: .orange,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("column2")))])
        )
        let col3 = KanbanColumn(
            id: "col3",
            title: "Column 3",
            color: .green,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("column3")))]),
            childPropertyKey: "phase"
        )
        let filter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("path1"))),
                .rule(FilterRule(field: .property("status"), op: .exists, value: .none))
            ]
        )

        // 1. Separate mode (default): all 4 notes with status appear as standalone cards; task3 absent.
        var view = WorkspaceView(
            title: "Work",
            filter: filter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2, col3], childNotes: .separate)
        )
        let separateResult = store.evaluateView(view)
        let separateBoard = try XCTUnwrap(separateResult.kanbanBoard)
        XCTAssertEqual(separateResult.matchingCount, 4)
        XCTAssertEqual(Set(separateBoard.buckets[0].entries.map(\.path)), Set(["path1/feature1.md", "path1/feature1/task1.md"]))
        XCTAssertEqual(separateBoard.buckets[1].entries.map(\.path), ["path1/feature1/task2.md"])
        XCTAssertEqual(separateBoard.buckets[2].entries.map(\.path), ["path1/feature1/task1/subitem1.md"])

        // 2. Hidden mode: only feature1 appears in Column 1.
        view.kanbanConfig = KanbanBoardConfig(columns: [col1, col2, col3], childNotes: .hidden)
        let hiddenResult = store.evaluateView(view)
        let hiddenBoard = try XCTUnwrap(hiddenResult.kanbanBoard)
        XCTAssertEqual(hiddenResult.matchingCount, 1)
        XCTAssertEqual(hiddenBoard.buckets[0].cards.map(\.entry.path), ["path1/feature1.md"])
        XCTAssertTrue(hiddenBoard.buckets[0].cards[0].children.isEmpty)
        XCTAssertTrue(hiddenBoard.buckets[1].cards.isEmpty)
        XCTAssertTrue(hiddenBoard.buckets[2].cards.isEmpty)

        // 3. Grouped mode: feature1 in Column 1 with direct children task1 and task2; subitem1 (depth 2) and task3 omitted.
        view.kanbanConfig = KanbanBoardConfig(columns: [col1, col2, col3], childNotes: .grouped)
        let groupedResult = store.evaluateView(view)
        let groupedBoard = try XCTUnwrap(groupedResult.kanbanBoard)
        XCTAssertEqual(groupedResult.matchingCount, 1)
        XCTAssertEqual(groupedBoard.buckets[0].cards.count, 1)
        XCTAssertTrue(groupedBoard.buckets[1].cards.isEmpty)
        XCTAssertTrue(groupedBoard.buckets[2].cards.isEmpty)

        let featureCard = groupedBoard.buckets[0].cards[0]
        XCTAssertEqual(featureCard.entry.path, "path1/feature1.md")
        XCTAssertEqual(Set(featureCard.children.map(\.entry.path)), Set(["path1/feature1/task1.md", "path1/feature1/task2.md"]))
        let childPropsCol1 = Dictionary(uniqueKeysWithValues: featureCard.children.map { ($0.entry.path, $0.propertyValue) })
        XCTAssertEqual(childPropsCol1["path1/feature1/task1.md"], "column1")
        XCTAssertEqual(childPropsCol1["path1/feature1/task2.md"], "column2")
        // Unread/matchingNotePaths still tracks attached children.
        XCTAssertTrue(groupedResult.matchingNotePaths.contains("path1/feature1/task2.md"))

        // 4. Moving feature1 to Column 3 updates only feature1; task1/task2 stay attached with their own statuses intact
        //    and switch to displaying Column 3's configured `phase` property.
        XCTAssertEqual(store.applyKanbanMove(path: "path1/feature1.md", to: col3, in: view), .moved)
        XCTAssertTrue(store.text(for: "path1/feature1/task1.md").contains("status: column1"))
        XCTAssertTrue(store.text(for: "path1/feature1/task2.md").contains("status: column2"))

        let movedBoard = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        XCTAssertTrue(movedBoard.buckets[0].cards.isEmpty)
        XCTAssertEqual(movedBoard.buckets[2].cards.count, 1)
        let movedCard = movedBoard.buckets[2].cards[0]
        XCTAssertEqual(movedCard.entry.path, "path1/feature1.md")
        XCTAssertEqual(Set(movedCard.children.map(\.entry.path)), Set(["path1/feature1/task1.md", "path1/feature1/task2.md"]))
        let childPropsCol3 = Dictionary(uniqueKeysWithValues: movedCard.children.map { ($0.entry.path, $0.propertyValue) })
        XCTAssertEqual(childPropsCol3["path1/feature1/task1.md"], "design")
        XCTAssertEqual(childPropsCol3["path1/feature1/task2.md"], "build")
    }

    func testChildNotesEdgeCasesRootNoteIntermediateFolderNoFallbackAndSearchPromotion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        // Top-level home.md with status must not swallow unrelated workspace notes.
        store.edit("home.md", text: "---\nstatus: col1\n---\n# Home\n")
        // Folder-owning note work/foo.md owns children under work/foo/.
        store.edit("work/foo.md", text: "---\nstatus: col1\n---\n# Foo Folder\n")
        store.edit("work/foo/child.md", text: "---\nstatus: col2\n---\n# Foo Child\n")
        // Intermediate folder without status is skipped -> import.md is a root, task1 attaches to it.
        store.edit("projects/spiti.md", text: "# Spiti Project\n")
        store.edit("projects/spiti/features/import.md", text: "---\nstatus: col1\n---\n# Import Feature\n")
        store.edit("projects/spiti/features/import/task1.md", text: "---\nstatus: col2\n---\n# Import Task 1\n")
        // Invisible parent (status=other, no fallback column) must not swallow visible child.
        store.edit("invisible/parent.md", text: "---\nstatus: other\n---\n# Invisible Parent\n")
        store.edit("invisible/parent/visible-child.md", text: "---\nstatus: col1\n---\n# Visible Child\n")

        let col1 = KanbanColumn(id: "c1", title: "Col 1", color: .blue, filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("col1")))]))
        let col2 = KanbanColumn(id: "c2", title: "Col 2", color: .green, filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("col2")))]))
        let view = WorkspaceView(
            title: "Edge Cases",
            filter: FilterGroup(match: .all, children: [.rule(FilterRule(field: .property("status"), op: .exists, value: .none))]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2], childNotes: .grouped)
        )

        let board = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        let col1Cards = Dictionary(uniqueKeysWithValues: board.buckets[0].cards.map { ($0.entry.path, $0.children.map(\.entry.path)) })

        XCTAssertNotNil(col1Cards["home.md"])
        XCTAssertEqual(col1Cards["home.md"], [], "Top-level home.md must not swallow unrelated workspace notes")
        XCTAssertEqual(col1Cards["work/foo.md"], ["work/foo/child.md"], "work/foo.md must own work/foo/ children")
        XCTAssertEqual(col1Cards["projects/spiti/features/import.md"], ["projects/spiti/features/import/task1.md"])
        XCTAssertEqual(col1Cards["invisible/parent/visible-child.md"], [], "Invisible parent without fallback column must not swallow visible child")

        // Live search matching only the child promotes it to a standalone card in its own column.
        let searchBoard = try XCTUnwrap(store.evaluateView(view, extraSearchText: "Import Task 1").kanbanBoard)
        XCTAssertTrue(searchBoard.buckets[0].cards.isEmpty)
        XCTAssertEqual(searchBoard.buckets[1].cards.map(\.entry.path), ["projects/spiti/features/import/task1.md"])
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testChildPropertyKeyFormatsAssignedToAndWorksOnFallbackColumn() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.notes.createGroup(name: "Test", displayName: "Owner", localFixture: true)
        let pablo = try store.notes.upsertVirtualMember(stableKey: "pablo", name: "Pablo", detail: nil)
        let pabloID = try XCTUnwrap(UUID(uuidString: pablo.id))
        try store.reload()

        store.edit("items/epic.md", text: "---\nstatus: unmapped\n---\n# Epic\n")
        store.edit(
            "items/epic/sub1.md",
            text: "---\nstatus: col1\nassigned_to: \"[@OldName](household-member:\(pabloID.uuidString))\"\n---\n# Sub 1\n"
        )
        store.edit("items/epic/sub2.md", text: "---\nstatus: col1\n---\n# Sub 2\n")

        let col1 = KanbanColumn(id: "c1", title: "Col 1", color: .blue, filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("col1")))]))
        var fallback = KanbanColumn.defaultFallback(startsFolded: false)
        fallback.childPropertyKey = "assigned_to"

        let view = WorkspaceView(
            title: "Fallback Board",
            filter: FilterGroup(match: .all, children: [.rule(FilterRule(field: .property("status"), op: .exists, value: .none))]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, fallback], childNotes: .grouped)
        )

        let board = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        // Fallback bucket must still erase bucket.column to nil while preserving childPropertyKey resolution.
        XCTAssertNil(board.buckets[1].column)
        XCTAssertEqual(board.buckets[1].cards.count, 1)
        let children = Dictionary(uniqueKeysWithValues: board.buckets[1].cards[0].children.map { ($0.entry.path, $0.propertyValue) })
        XCTAssertEqual(children["items/epic/sub1.md"], "Pablo")
        XCTAssertNil(children["items/epic/sub2.md"] ?? nil)
    }
    #endif

    func testChildPropertyLabelUsesWorkspacePropertyType() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("items/epic.md", text: "# Epic\n")
        store.edit("items/epic/task.md", text: "---\nlabel: true\n---\n# Task\n")
        var fallback = KanbanColumn.defaultFallback(startsFolded: false)
        fallback.childPropertyKey = "label"
        let view = WorkspaceView(
            title: "Board",
            filter: FilterGroup(),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [fallback], childNotes: .grouped)
        )

        let inferredChild = try XCTUnwrap(store.evaluateView(view).kanbanBoard?.buckets.first?.cards.first?.children.first)
        XCTAssertEqual(inferredChild.propertyValue, "Yes")

        try store.setPropertyType(.string, forKey: "label")

        let typedChild = try XCTUnwrap(store.evaluateView(view).kanbanBoard?.buckets.first?.cards.first?.children.first)
        XCTAssertEqual(typedChild.propertyValue, "true")
    }

    func testChildNotesAndChildPropertyKeyCodableRoundTripAndCanonicalStrictness() throws {
        // Legacy payload without childNotes or childPropertyKey decodes cleanly to defaults.
        let legacyJSON = Data("""
        {
          "columns": [
            {
              "id": "planning",
              "title": "Planning",
              "color": "blue",
              "startsFolded": false,
              "rules": [{"id": "r1", "key": "status", "target": {"kind": "value", "value": "planning"}}]
            }
          ]
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(KanbanBoardConfig.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.childNotes, .separate)
        XCTAssertNil(decodedLegacy.columns[0].childPropertyKey)

        // Lenient decoding of an unknown childNotes value falls back to .separate without dropping the board.
        let unknownModeJSON = Data("""
        {
          "childNotes": "future-mode",
          "columns": [
            {
              "id": "planning",
              "title": "Planning",
              "color": "blue",
              "startsFolded": false,
              "childPropertyKey": "   ",
              "rules": [{"id": "r1", "key": "status", "target": {"kind": "value", "value": "planning"}}]
            }
          ]
        }
        """.utf8)
        let lenientDecoded = try JSONDecoder().decode(KanbanBoardConfig.self, from: unknownModeJSON)
        XCTAssertEqual(lenientDecoded.childNotes, .separate)
        XCTAssertNil(lenientDecoded.columns[0].childPropertyKey)

        // Canonical strict decoding rejects unknown childNotes values.
        let strictDecoder = JSONDecoder()
        strictDecoder.userInfo[.requireCanonicalViewQuery] = true
        XCTAssertThrowsError(try strictDecoder.decode(KanbanBoardConfig.self, from: unknownModeJSON))

        // Full round-trip with .grouped and trimmed childPropertyKey.
        let config = KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: "planning",
                    title: "Planning",
                    color: .blue,
                    filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("planning")))]),
                    childPropertyKey: "  phase  "
                )
            ],
            childNotes: .grouped
        )
        XCTAssertEqual(config.columns[0].childPropertyKey, "phase")
        let encoded = try JSONEncoder().encode(config)
        let roundTripped = try strictDecoder.decode(KanbanBoardConfig.self, from: encoded)
        XCTAssertEqual(roundTripped, config)
    }

    func testGroupedKanbanBoardMountsNativeCollectionViewListHierarchy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("work/epic.md", text: "---\nstatus: active\n---\n# Epic\nParent description\n")
        for idx in 1...7 {
            store.edit("work/epic/task\(idx).md", text: "---\nstatus: active\nphase: step\(idx)\n---\n# Task \(idx)\n")
        }

        let activeCol = KanbanColumn(
            id: "active",
            title: "Active",
            color: .blue,
            filter: FilterGroup(children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("active")))]),
            childPropertyKey: "phase"
        )
        let view = WorkspaceView(
            title: "Grouped",
            filter: FilterGroup(match: .all, children: [.rule(FilterRule(field: .property("status"), op: .exists, value: .none))]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [activeCol], childNotes: .grouped)
        )
        let board = try XCTUnwrap(store.evaluateView(view).kanbanBoard)
        XCTAssertEqual(board.buckets[0].cards.count, 1)
        XCTAssertEqual(board.buckets[0].cards[0].children.count, 7)

        let boardView = KanbanBoardView(
            board: board,
            explicitColumns: [activeCol],
            editableTitle: nil,
            showsFilterBar: false,
            hasActiveFilters: false,
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            onEditColumns: {},
            onEditFilters: {},
            filterBar: { EmptyView() }
        )
        let (window, host) = mountInWindow(boardView, size: CGSize(width: 1024, height: 768))
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: host.view).isEmpty, "Grouped KanbanBoardView must mount a real UICollectionView")
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        // 1 parent card cell + 5 collapsed child row cells + 1 "Show 2 more" cell = 7 native UICollectionViewListCells
        XCTAssertGreaterThanOrEqual(cells.count, 7, "Grouped KanbanBoardView must mount native UICollectionViewListCell rows for parent, visible children, and overflow toggle (found \(cells.count))")
    }

    func testKanbanColumnsEditorMountsNativeListAndSchematicPicker() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        var config = KanbanBoardConfig.fizzyDefaults
        config.childNotes = .grouped
        let sheet = KanbanColumnsEditorSheet(store: store, config: config) { _ in }
        let (window, host) = mountInWindow(sheet, size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UINavigationBar.self, in: host.view).isEmpty, "KanbanColumnsEditorSheet must mount a real UINavigationBar")
        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: host.view).isEmpty, "KanbanColumnsEditorSheet must mount a real UICollectionView")
        XCTAssertFalse(collectSubviews(of: UICollectionViewListCell.self, in: host.view).isEmpty, "KanbanColumnsEditorSheet must mount real UICollectionViewListCell rows")
        #if !targetEnvironment(macCatalyst)
        let segmentedControls = collectSubviews(of: UISegmentedControl.self, in: host.view)
        XCTAssertTrue(
            segmentedControls.contains(where: { $0.numberOfSegments == 3 }),
            "KanbanColumnsEditorSheet must mount a real 3-segment UISegmentedControl for Nested Notes"
        )
        #endif
    }

    func testKanbanColumnRuleEditorMountsNativeFormAndTextField() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        struct FallbackColumnEditorHost: View {
            let store: WorkspaceStore
            @State var column = KanbanColumn(
                id: KanbanBoardConfig.maybeColumnID,
                title: "Maybe?",
                color: .indigo,
                startsFolded: false,
                isFallback: true,
                filter: FilterGroup(),
                childPropertyKey: "status"
            )
            var body: some View {
                NavigationStack {
                    KanbanColumnRuleEditorView(store: store, column: $column)
                }
            }
        }
        let (window, host) = mountInWindow(FallbackColumnEditorHost(store: store), size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount a real UICollectionView")
        let textFields = collectSubviews(of: UITextField.self, in: host.view)
        XCTAssertTrue(
            textFields.contains(where: { $0.text == "status" || $0.placeholder?.contains("Property key") == true }),
            "KanbanColumnRuleEditorView must mount the Child Row Property UITextField (found: \(textFields.map { ($0.text ?? "", $0.placeholder ?? "") }))"
        )
    }

    func testKanbanMoveAppliesPathMoveAndPropertyFromCombinedOrFilter() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("path1/task.md", text: "---\nmosaico: true\nstatus: in-progress\n---\n# Task\n")

        let doneFilter = FilterGroup(match: .any, children: [
            .rule(FilterRule(field: .path, op: .startsWith, value: .string("path1/completed-work"))),
            .group(FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("status"), op: .equals, value: .string("done"))),
                .rule(FilterRule(
                    field: .createdAt,
                    op: .greaterThan,
                    value: .date(.relative(amount: 12, unit: .hours, direction: .ago))
                ))
            ]))
        ])
        let doneColumn = KanbanColumn(id: "done", title: "Done", color: .green, filter: doneFilter)
        let view = WorkspaceView(
            id: "v-combined",
            title: "Work",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("path1"))),
                .rule(FilterRule(field: .property("mosaico"), op: .equals, value: .string("true")))
            ]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [.defaultFallback(), doneColumn])
        )

        let outcome = store.applyKanbanMove(path: "path1/task.md", to: doneColumn, in: view)
        XCTAssertEqual(outcome, .moved)

        let movedPath = "path1/completed-work/task.md"
        XCTAssertTrue(store.exists(movedPath), "Dropping into Done should move the note under path1/completed-work")
        XCTAssertFalse(store.exists("path1/task.md"))
        let doc = NoteDocument(store.text(for: movedPath))
        XCTAssertEqual(doc.userProperties.first(where: { $0.key == "status" })?.value, "done")
    }

    func testKanbanColumnSupportsFullViewFilterGroupAndEvaluatesTagsAndExclusions() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("urgent-task.md", text: "# Urgent\n\n#urgent\n")
        store.edit("normal-task.md", text: "# Normal\n\n#backlog\n")

        let tagFilter = FilterGroup(match: .all, children: [
            .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["urgent"])))
        ])
        let urgentColumn = KanbanColumn(id: "urgent", title: "Urgent", color: .red, filter: tagFilter)
        XCTAssertEqual(urgentColumn.filter, tagFilter)
        XCTAssertTrue(urgentColumn.isValid)
        XCTAssertTrue(urgentColumn.hasMatchingCriteria)
        XCTAssertTrue(urgentColumn.acceptsCardDrop)

        let config = KanbanBoardConfig(columns: [
            urgentColumn,
            .defaultFallback()
        ])
        let view = WorkspaceView(
            id: "v-tags",
            title: "Tag Kanban",
            viewAs: .kanban,
            kanbanConfig: config
        )
        let evaluation = store.evaluateView(view)
        let board = try XCTUnwrap(evaluation.kanbanBoard)
        let urgentBucket = try XCTUnwrap(board.buckets.first(where: { $0.id == "urgent" }))
        let fallbackBucket = try XCTUnwrap(board.buckets.first(where: { $0.id == KanbanBoardConfig.maybeColumnID }))

        XCTAssertEqual(urgentBucket.entries.map(\.path), ["urgent-task.md"])
        XCTAssertEqual(fallbackBucket.entries.map(\.path), ["normal-task.md"])

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(KanbanBoardConfig.self, from: encoded)
        XCTAssertEqual(decoded.columns.first, urgentColumn)
    }

    func testKanbanBoardConfigMoveColumnReordersDeterministically() {
        var config = KanbanBoardConfig.fizzyDefaults
        XCTAssertEqual(config.columns.map(\.id), [
            KanbanBoardConfig.defaultNotNowID,
            KanbanBoardConfig.maybeColumnID,
            KanbanBoardConfig.defaultDoneID
        ])

        XCTAssertTrue(config.moveColumn(id: KanbanBoardConfig.defaultDoneID, toPositionOf: KanbanBoardConfig.defaultNotNowID))
        XCTAssertEqual(config.columns.map(\.id), [
            KanbanBoardConfig.defaultDoneID,
            KanbanBoardConfig.defaultNotNowID,
            KanbanBoardConfig.maybeColumnID
        ])

        XCTAssertTrue(config.moveColumn(id: KanbanBoardConfig.defaultDoneID, toPositionOf: KanbanBoardConfig.maybeColumnID))
        XCTAssertEqual(config.columns.map(\.id), [
            KanbanBoardConfig.defaultNotNowID,
            KanbanBoardConfig.maybeColumnID,
            KanbanBoardConfig.defaultDoneID
        ])

        XCTAssertFalse(config.moveColumn(id: KanbanBoardConfig.defaultDoneID, toPositionOf: KanbanBoardConfig.defaultDoneID))
        XCTAssertFalse(config.moveColumn(id: "missing-id", toPositionOf: KanbanBoardConfig.defaultDoneID))

        XCTAssertTrue(config.reorderColumns(to: [
            KanbanBoardConfig.maybeColumnID,
            KanbanBoardConfig.defaultDoneID,
            KanbanBoardConfig.defaultNotNowID
        ]))
        XCTAssertEqual(config.columns.map(\.id), [
            KanbanBoardConfig.maybeColumnID,
            KanbanBoardConfig.defaultDoneID,
            KanbanBoardConfig.defaultNotNowID
        ])
        XCTAssertFalse(config.reorderColumns(to: [
            KanbanBoardConfig.maybeColumnID,
            KanbanBoardConfig.defaultDoneID,
            KanbanBoardConfig.defaultNotNowID
        ]))
    }

    func testKanbanColumnDragPayloadRoundTripsAndIgnoresNotePaths() {
        let encoded = KanbanColumnDragPayload.encode(columnID: "col-123")
        XCTAssertEqual(KanbanColumnDragPayload.decode(encoded), "col-123")
        XCTAssertNil(KanbanColumnDragPayload.decode("projects/spiti/work/task"))
        XCTAssertNil(KanbanColumnDragPayload.decode(KanbanColumnDragPayload.prefix))
    }

    func testKanbanColumnsEditorMountsSplitViewOnRegularWidth() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sheet = KanbanColumnsEditorSheet(
            store: store,
            config: .fizzyDefaults,
            initialSelection: .column(KanbanBoardConfig.defaultDoneID)
        ) { _ in }
            .environment(\.horizontalSizeClass, .regular)

        let (window, host) = mountInWindow(sheet, size: CGSize(width: 900, height: 700))
        defer { window.isHidden = true }

        XCTAssertFalse(
            collectChildViewControllers(of: UISplitViewController.self, in: host).isEmpty,
            "KanbanColumnsEditorSheet must mount a real UISplitViewController on regular width"
        )
        XCTAssertFalse(
            collectSubviews(of: UICollectionView.self, in: host.view).isEmpty,
            "KanbanColumnsEditorSheet split view must mount real UICollectionView lists"
        )
    }

    func testPathSettingsSheetMountsSplitViewOnRegularWidth() throws {
        let dir = try makeTempDir()
        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let target = SettingsPathTarget(scopePath: "projects/spiti", isDirectory: true, displayTitle: "spiti")
        let sheet = PathSettingsSheet(
            store: store,
            sync: sync,
            target: target,
            contributedSections: [
                PathSettingsSectionItem.folderSidebarSortSection(store: store, sync: sync, target: target)
            ].compactMap { $0 }
        )
        .environment(\.horizontalSizeClass, .regular)

        let (window, host) = mountInWindow(sheet, size: CGSize(width: 900, height: 700))
        defer { window.isHidden = true }

        XCTAssertFalse(
            collectChildViewControllers(of: UISplitViewController.self, in: host).isEmpty,
            "PathSettingsSheet must mount a real UISplitViewController on regular width"
        )
        XCTAssertFalse(
            collectSubviews(of: UICollectionView.self, in: host.view).isEmpty,
            "PathSettingsSheet split view must mount real UICollectionView lists"
        )
    }

    // MARK: - Inline Kanban Column & Note Open Target Tests

    func testKanbanNoteOpenTargetRoundTripAndDefaults() throws {
        for target in KanbanOpenTargets.allowed {
            var view = WorkspaceView(title: "Board", viewAs: .kanban)
            var config = KanbanBoardConfig.fizzyDefaults
            config.openTarget = target
            view.kanbanConfig = config

            let markdown = ViewDocument.serialize(view)
            if target == .currentPane {
                XCTAssertFalse(
                    markdown.contains("openTarget"),
                    "Default currentPane openTarget should be omitted from serialized view JSON"
                )
            } else {
                XCTAssertTrue(
                    markdown.contains("\"openTarget\": \"\(target.wireValue)\"")
                        || markdown.contains("\"openTarget\" : \"\(target.wireValue)\""),
                    "Expected serialized JSON to include openTarget \(target.wireValue)"
                )
            }

            let parsed = try XCTUnwrap(ViewDocument.parse(path: "board.md", markdown: markdown))
            XCTAssertEqual(parsed.effectiveKanbanConfig.openTarget, target)
        }

        // Board without openTarget defaults to .currentPane
        let defaultMarkdown = """
        ---
        type: view
        ---

        # Default Board

        ```spiti-view
        {"viewAs":"kanban","kanbanConfig":{"columns":[{"id":"done","title":"Done","color":"green","startsFolded":false}]}}
        ```
        """
        let defaultParsed = try XCTUnwrap(ViewDocument.parse(path: "default.md", markdown: defaultMarkdown))
        XCTAssertEqual(defaultParsed.effectiveKanbanConfig.openTarget, .currentPane)
    }

    func testKanbanColumnBlockParserValidAndInvalid() {
        let valid = KanbanColumnBlockParser.parse("""
        # comment
        path: /projects/spiti/work/kanban
        column: col-backlog
        """)
        XCTAssertEqual(
            valid,
            .valid(KanbanColumnBlockSpec(path: "/projects/spiti/work/kanban", column: "col-backlog"))
        )

        let quoted = KanbanColumnBlockParser.parse("""
        PATH: "/board"
        Column: 'In Progress'
        """)
        XCTAssertEqual(
            quoted,
            .valid(KanbanColumnBlockSpec(path: "/board", column: "In Progress"))
        )

        if case .valid(let spec) = valid {
            let serialized = KanbanColumnBlockParser.serialize(spec)
            XCTAssertEqual(serialized, "path: /projects/spiti/work/kanban\ncolumn: col-backlog")
            XCTAssertEqual(KanbanColumnBlockParser.parse(serialized), .valid(spec))
        }

        if case .invalid = KanbanColumnBlockParser.parse("path: /board") {
            // expected
        } else {
            XCTFail("Expected missing column to be invalid")
        }

        if case .invalid = KanbanColumnBlockParser.parse("column: col1") {
            // expected
        } else {
            XCTFail("Expected missing path to be invalid")
        }

        if case .invalid = KanbanColumnBlockParser.parse("not-a-key-value") {
            // expected
        } else {
            XCTFail("Expected malformed line to be invalid")
        }
    }

    func testKanbanColumnResolutionMatchesFullBoardFirstMatchWinsRenameReorderAndExtends() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("work/item-a.md", text: "---\nstatus: active\npriority: high\n---\n# Item A\n")
        store.edit("work/item-b.md", text: "---\npriority: high\n---\n# Item B\n")
        store.edit("work/item-c.md", text: "---\nstatus: done\n---\n# Item C\n")

        // Overlapping filters: item-a matches both col-1 (status=active) and col-2 (priority=high).
        // Full-board first-match-wins places item-a ONLY in col-1, so col-2 must contain ONLY item-b.
        var boardView = WorkspaceView(
            id: "work/board.md",
            title: "Work Board",
            filter: FilterGroup(children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("work/")))
            ]),
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(
                columns: [
                    KanbanColumn(
                        id: "col-active",
                        title: "Active",
                        color: .blue,
                        filter: FilterGroup(children: [
                            .rule(FilterRule(field: .property("status"), op: .equals, value: .string("active")))
                        ])
                    ),
                    KanbanColumn(
                        id: "col-high",
                        title: "High Priority",
                        color: .orange,
                        filter: FilterGroup(children: [
                            .rule(FilterRule(field: .property("priority"), op: .equals, value: .string("high")))
                        ])
                    ),
                    KanbanColumn(
                        id: "col-dup-a",
                        title: "Done",
                        color: .green,
                        filter: FilterGroup(children: [
                            .rule(FilterRule(field: .property("status"), op: .equals, value: .string("done")))
                        ])
                    ),
                    KanbanColumn(
                        id: "col-dup-b",
                        title: "Done",
                        color: .teal,
                        filter: FilterGroup(children: [
                            .rule(FilterRule(field: .property("status"), op: .equals, value: .string("archived-done")))
                        ])
                    ),
                ],
                openTarget: .newTab
            )
        )
        store.edit("work/board.md", text: ViewDocument.serialize(boardView))

        // Embedded by logical path and stable column ID
        let specHigh = KanbanColumnBlockSpec(path: "/work/board", column: "col-high")
        let resHigh = specHigh.resolve(in: store, hostPath: "home.md")
        guard case .resolved(_, _, let logicalPath, let bucket, _, let openTarget) = resHigh else {
            return XCTFail("Expected resolved kanban column, got \(resHigh)")
        }
        XCTAssertEqual(logicalPath, "/work/board")
        XCTAssertEqual(bucket.id, "col-high")
        XCTAssertEqual(bucket.entries.map(\.path), ["work/item-b.md"])
        XCTAssertEqual(openTarget, .newTab)

        // Duplicate column titles resolve unambiguously by stable ID
        let specDupB = KanbanColumnBlockSpec(path: "/work/board", column: "col-dup-b")
        if case .resolved(_, _, _, let dupBucket, _, _) = specDupB.resolve(in: store, hostPath: "home.md") {
            XCTAssertEqual(dupBucket.id, "col-dup-b")
            XCTAssertTrue(dupBucket.cards.isEmpty)
        } else {
            XCTFail("Expected duplicate-title column to resolve unambiguously by ID")
        }

        // Rename and reorder column -> stable ID still resolves and reflects new title & openTarget
        boardView.kanbanConfig?.columns[1].title = "Urgent"
        boardView.kanbanConfig?.columns.swapAt(0, 1)
        boardView.kanbanConfig?.openTarget = .splitRight
        store.edit("work/board.md", text: ViewDocument.serialize(boardView))

        let afterRename = specHigh.resolve(in: store, hostPath: "home.md")
        guard case .resolved(_, _, _, let renamedBucket, _, let updatedTarget) = afterRename else {
            return XCTFail("Expected renamed/reordered column to still resolve by ID")
        }
        XCTAssertEqual(renamedBucket.title, "Urgent")
        // Now col-high is first, so item-a moves into it too!
        XCTAssertEqual(Set(renamedBucket.entries.map(\.path)), Set(["work/item-a.md", "work/item-b.md"]))
        XCTAssertEqual(updatedTarget, .splitRight)

        // Hand-authored title fallback works
        let byTitle = KanbanColumnBlockSpec(path: "/work/board", column: "Urgent")
        if case .resolved(_, _, _, let titleBucket, _, _) = byTitle.resolve(in: store, hostPath: "home.md") {
            XCTAssertEqual(titleBucket.id, "col-high")
        } else {
            XCTFail("Expected title fallback to resolve")
        }

        // Error states
        let missingBoard = KanbanColumnBlockSpec(path: "/does-not-exist", column: "col-high")
        if case .boardNotFound = missingBoard.resolve(in: store, hostPath: "home.md") {} else {
            XCTFail("Expected boardNotFound")
        }

        let missingColumn = KanbanColumnBlockSpec(path: "/work/board", column: "nonexistent")
        if case .columnNotFound = missingColumn.resolve(in: store, hostPath: "home.md") {} else {
            XCTFail("Expected columnNotFound")
        }

        let todosView = WorkspaceView(id: "work/todos.md", title: "Todos", viewAs: .todos)
        store.edit("work/todos.md", text: ViewDocument.serialize(todosView))
        let wrongType = KanbanColumnBlockSpec(path: "/work/todos", column: "col-high")
        if case .notAKanbanBoard = wrongType.resolve(in: store, hostPath: "home.md") {} else {
            XCTFail("Expected notAKanbanBoard")
        }
    }

    func testSegmentedCodecAndSessionKanbanColumnInsertUpdateDeleteAndUndo() throws {
        let initial = "# Dashboard\n\nIntro line.\n"
        let session = SegmentedEditorSession()
        session.path = "dashboard.md"
        session.allowsEditing = true
        var savedBody = initial
        session.onEdit = { _, updated in
            savedBody = updated
            return true
        }
        session.loadFromBody(initial, preserveBlockIDs: false)

        let rawCode = KanbanColumnBlockParser.serialize(
            KanbanColumnBlockSpec(path: "/work/board", column: "col-active")
        )
        session.insertKanbanColumnBlock(rawCode: rawCode)

        let insertedBlock = session.parsed.blocks.first { block in
            if case .kanbanColumn = block { return true }
            return false
        }
        let blockID = try XCTUnwrap(insertedBlock?.id)
        XCTAssertTrue(savedBody.contains("```kanban-column\npath: /work/board\ncolumn: col-active\n```"))

        // Round-trip through codec
        let reparsed = SegmentedDocumentCodec.parse(savedBody)
        XCTAssertTrue(reparsed.blocks.contains { block in
            if case .kanbanColumn(_, let code, _) = block {
                return code == rawCode
            }
            return false
        })

        // Undo reverts the insertion cleanly
        session.undoManager.undo()
        XCTAssertFalse(savedBody.contains("```kanban-column"))

        // Redo restores it, then update & delete work
        session.undoManager.redo()
        XCTAssertTrue(savedBody.contains("column: col-active"))

        let updatedCode = KanbanColumnBlockParser.serialize(
            KanbanColumnBlockSpec(path: "/work/board", column: "col-done")
        )
        let currentBlockID = try XCTUnwrap(session.parsed.blocks.first {
            if case .kanbanColumn = $0 { return true }
            return false
        }?.id)
        session.updateKanbanColumnBlock(blockID: currentBlockID, rawCode: updatedCode)
        XCTAssertTrue(savedBody.contains("column: col-done"))

        session.deleteKanbanColumnBlock(blockID: currentBlockID)
        XCTAssertFalse(savedBody.contains("```kanban-column"))
        _ = blockID
    }

    func testInsertKanbanColumnAtCursorSplitsProseSurvivesPickerBlurAndRestoresCursorOnUndo() throws {
        let initial = "# Dashboard\n\n## Needs Decision\n\n## In Progress\n\n## Notes\n"
        let session = SegmentedEditorSession()
        session.path = "dashboard.md"
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var savedBody = initial
        session.onEdit = { _, updated in
            savedBody = updated
            return true
        }
        session.loadFromBody(initial, preserveBlockIDs: false)
        XCTAssertEqual(session.parsed.blocks.count, 1)
        guard case .prose(let proseID, let proseText) = session.parsed.blocks[0] else {
            return XCTFail("Expected single prose block")
        }

        // Put cursor on the blank line between "## Needs Decision" and "## In Progress".
        let ns = proseText as NSString
        let afterFirstHeading = ns.range(of: "## Needs Decision\n").upperBound
        session.setSelection(.prose(ProseSliceID(blockID: proseID)))
        session.updateProseSelection(blockID: proseID, selection: NSRange(location: afterFirstHeading, length: 0))

        // Simulate opening ⌘P or the "..." picker sheet: editor blurs and loses all live focus.
        session.resegmentAfterProseBlur(blockID: proseID)
        session.setSelection(nil, pruneEmptyProse: false)
        XCTAssertFalse(session.isAnyBlockFocused)

        // Insert first column via external snippet (exact path used by ⌘P and "..." picker sheet).
        let firstSnippet = KanbanColumnBlockParser.formatFencedBlock(
            KanbanColumnBlockSpec(path: "/work/board", column: "col-needs-decision")
        )
        session.insertExternalSnippet(firstSnippet, undoActionName: "Insert Kanban Column")

        XCTAssertEqual(session.parsed.blocks.count, 3)
        if case .prose(_, let before) = session.parsed.blocks[0],
           case .kanbanColumn(let firstKanbanID, let firstCode, _) = session.parsed.blocks[1],
           case .prose(_, let after) = session.parsed.blocks[2] {
            XCTAssertEqual(before, "# Dashboard\n\n## Needs Decision")
            XCTAssertTrue(firstCode.contains("column: col-needs-decision"))
            XCTAssertEqual(after, "## In Progress\n\n## Notes")
            XCTAssertEqual(session.selectedBlockID, firstKanbanID)
        } else {
            XCTFail("Expected [prose, kanbanColumn, prose], got \(session.parsed.blocks)")
        }

        let needsRange = try XCTUnwrap(savedBody.range(of: "## Needs Decision"))
        let embedRange = try XCTUnwrap(savedBody.range(of: "column: col-needs-decision"))
        let inProgressRange = try XCTUnwrap(savedBody.range(of: "## In Progress"))
        XCTAssertLessThan(needsRange.upperBound, embedRange.lowerBound)
        XCTAssertLessThan(embedRange.upperBound, inProgressRange.lowerBound)

        // Consecutive insert without re-focusing prose stays right after the first embed, before "## In Progress".
        let secondSnippet = KanbanColumnBlockParser.formatFencedBlock(
            KanbanColumnBlockSpec(path: "/work/board", column: "col-in-progress")
        )
        session.insertExternalSnippet(secondSnippet, undoActionName: "Insert Kanban Column")
        XCTAssertEqual(session.parsed.blocks.count, 4)
        if case .kanbanColumn(_, let secondCode, _) = session.parsed.blocks[2] {
            XCTAssertTrue(secondCode.contains("column: col-in-progress"))
        } else {
            XCTFail("Expected second kanban column at index 2, got \(session.parsed.blocks)")
        }

        // Undo both inserts -> merges prose back cleanly and restores original cursor offset.
        session.undo()
        XCTAssertEqual(session.parsed.blocks.count, 3)
        session.undo()
        XCTAssertEqual(session.parsed.blocks.count, 1)
        XCTAssertEqual(savedBody, initial)
        XCTAssertEqual(session.proseFocusSelection, NSRange(location: afterFirstHeading, length: 0))
    }

    func testInsertKanbanColumnHonorsProseStartTitleEmptyProseChecklistAndClearsOnNoteSwitch() throws {
        let snippet = KanbanColumnBlockParser.formatFencedBlock(
            KanbanColumnBlockSpec(path: "/work/board", column: "col-active")
        )

        // 1. Cursor at offset 0 of prose (followed by blur) inserts BEFORE the prose block.
        do {
            let initial = "# Top Insert\n\nExisting paragraph.\n"
            let session = SegmentedEditorSession()
            session.allowsEditing = true
            session.persistDebounceNanoseconds = 0
            var saved = initial
            session.onEdit = { _, updated in saved = updated; return true }
            session.loadFromBody(initial, preserveBlockIDs: false)
            let proseID = try XCTUnwrap(session.parsed.blocks.first?.id)
            session.setSelection(.prose(ProseSliceID(blockID: proseID)))
            session.updateProseSelection(blockID: proseID, selection: NSRange(location: 0, length: 0))
            session.resegmentAfterProseBlur(blockID: proseID)
            session.setSelection(nil, pruneEmptyProse: false)

            session.insertExternalSnippet(snippet, undoActionName: "Insert Kanban Column")
            XCTAssertEqual(session.parsed.blocks.count, 2)
            if case .kanbanColumn = session.parsed.blocks[0],
               case .prose(_, let trailing) = session.parsed.blocks[1] {
                XCTAssertEqual(trailing, "# Top Insert\n\nExisting paragraph.")
            } else {
                XCTFail("Expected kanban column before prose, got \(session.parsed.blocks)")
            }
            let embedIdx = try XCTUnwrap(saved.range(of: "```kanban-column")?.lowerBound)
            let proseIdx = try XCTUnwrap(saved.range(of: "Existing paragraph.")?.lowerBound)
            XCTAssertLessThan(embedIdx, proseIdx)
        }

        // 2. Cursor at top of leading prose (followed by blur) inserts at block index 0.
        do {
            let initial = "# Title Focus\n\nBody text.\n"
            let session = SegmentedEditorSession()
            session.allowsEditing = true
            session.persistDebounceNanoseconds = 0
            session.onEdit = { _, _ in true }
            session.loadFromBody(initial, preserveBlockIDs: false)
            session.focusDocumentTop()
            session.setSelection(nil, pruneEmptyProse: false)

            session.insertExternalSnippet(snippet, undoActionName: "Insert Kanban Column")
            if case .kanbanColumn = session.parsed.blocks.first {} else {
                XCTFail("Expected kanban column at index 0 when cursor was at top of note, got \(session.parsed.blocks)")
            }
        }

        // 3. Cursor in an empty prose block between two blocks survives resegmentAfterProseBlur removal.
        do {
            let initial = "# Middle Empty\n\n```kanban-column\npath: /work/board\ncolumn: col-a\n```\n\n```kanban-column\npath: /work/board\ncolumn: col-b\n```\n"
            let session = SegmentedEditorSession()
            session.allowsEditing = true
            session.persistDebounceNanoseconds = 0
            session.onEdit = { _, _ in true }
            session.loadFromBody(initial, preserveBlockIDs: false)
            XCTAssertEqual(session.parsed.blocks.count, 3)

            let emptyProseID = UUID()
            session.parsed.blocks.insert(.prose(id: emptyProseID, text: ""), at: 2)
            session.focusProseBlock(emptyProseID, at: 0)
            // Blur removes the empty prose block, but must remap anchor to block index 2 (between col-a and col-b).
            session.resegmentAfterProseBlur(blockID: emptyProseID)
            session.setSelection(nil, pruneEmptyProse: false)
            XCTAssertEqual(session.parsed.blocks.count, 3)

            session.insertExternalSnippet(snippet, undoActionName: "Insert Kanban Column")
            XCTAssertEqual(session.parsed.blocks.count, 4)
            if case .kanbanColumn(_, let first, _) = session.parsed.blocks[1],
               case .kanbanColumn(_, let middle, _) = session.parsed.blocks[2],
               case .kanbanColumn(_, let last, _) = session.parsed.blocks[3] {
                XCTAssertTrue(first.contains("col-a"))
                XCTAssertTrue(middle.contains("col-active"))
                XCTAssertTrue(last.contains("col-b"))
            } else {
                XCTFail("Expected inserted column between col-a and col-b, got \(session.parsed.blocks)")
            }
        }

        // 4. Cursor on a middle checklist item splits the checklist right after that item.
        do {
            let initial = "# Checklist Split\n\n- [ ] First\n- [ ] Second\n- [ ] Third\n"
            let session = SegmentedEditorSession()
            session.allowsEditing = true
            session.persistDebounceNanoseconds = 0
            session.onEdit = { _, _ in true }
            session.loadFromBody(initial, preserveBlockIDs: false)
            guard session.parsed.blocks.count > 1,
                  case .checklist(_, let items) = session.parsed.blocks[1], items.count == 3 else {
                return XCTFail("Expected 3-item checklist")
            }
            session.focusChecklistItem(items[0].id)
            session.setSelection(nil, pruneEmptyProse: false)

            session.insertExternalSnippet(snippet, undoActionName: "Insert Kanban Column")
            XCTAssertEqual(session.parsed.blocks.count, 4)
            if case .checklist(_, let beforeItems) = session.parsed.blocks[1],
               case .kanbanColumn = session.parsed.blocks[2],
               case .checklist(_, let afterItems) = session.parsed.blocks[3] {
                XCTAssertEqual(beforeItems.map(\.title), ["First"])
                XCTAssertEqual(afterItems.map(\.title), ["Second", "Third"])
            } else {
                XCTFail("Expected [prose, checklist(1), kanbanColumn, checklist(2)], got \(session.parsed.blocks)")
            }
        }

        // 5. Switching notes (preserveBlockIDs: false) clears remembered anchor so insert appends cleanly.
        do {
            let session = SegmentedEditorSession()
            session.allowsEditing = true
            session.persistDebounceNanoseconds = 0
            session.onEdit = { _, _ in true }
            session.loadFromBody("# Note A\n\nAlpha\n", preserveBlockIDs: false)
            session.focusDocumentTop()
            session.setSelection(nil, pruneEmptyProse: false)

            session.loadFromBody("# Note B\n\nBeta\n", preserveBlockIDs: false)
            session.insertExternalSnippet(snippet, undoActionName: "Insert Kanban Column")
            XCTAssertEqual(session.parsed.blocks.count, 2)
            if case .prose(_, let first) = session.parsed.blocks[0],
               case .kanbanColumn = session.parsed.blocks[1] {
                XCTAssertEqual(first, "# Note B\n\nBeta")
            } else {
                XCTFail("Expected append after note switch with no cursor placed, got \(session.parsed.blocks)")
            }
        }
    }

    func testSegmentedProseTextViewReportsFinalCursorBeforeBlur() throws {
        var markdown = "First paragraph\n\nSecond paragraph"
        var events: [String] = []
        var latestSelection: NSRange?

        let view = SegmentedProseTextView(
            markdown: Binding(get: { markdown }, set: { markdown = $0 }),
            actionTrigger: .constant(.none),
            isEditable: true,
            accentUIColor: .systemBlue,
            requestFocusToken: 0,
            workspaceRevisionTick: 0,
            resolveLinkPresentation: { _ in nil },
            onFocusChanged: { focused in
                events.append(focused ? "focus:true" : "focus:false")
            },
            onActiveStateChanged: { _ in },
            onOpenLink: { _ in },
            onOpenTag: { _ in },
            onPromoteLine: { _ in nil },
            onOpenCreatedPage: { _ in },
            onSpawnChecklist: { _, _, _ in },
            onAttach: { _ in },
            onInsertAttachments: { _, _, _ in },
            onBackspaceAtStart: { false },
            onSelectionChanged: { range in
                latestSelection = range
                events.append("sel:\(range.location)")
            }
        )

        let (window, host) = mountInWindow(view, size: CGSize(width: 420, height: 300))
        defer { window.isHidden = true }

        let tv = try XCTUnwrap(collectSubviews(of: UITextView.self, in: host.view).first)
        let targetOffset = (markdown as NSString).range(of: "Second").location
        tv.becomeFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        tv.selectedRange = NSRange(location: targetOffset, length: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        tv.resignFirstResponder()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(latestSelection?.location, targetOffset)
        let blurIndex = try XCTUnwrap(events.lastIndex(of: "focus:false"))
        let selIndex = try XCTUnwrap(events.lastIndex(of: "sel:\(targetOffset)"))
        XCTAssertLessThan(selIndex, blurIndex, "Final cursor offset must be reported before focus:false clears live focus")
    }

    func testInsertKanbanColumnCommandIsRegistered() {
        let def = Spiti.CommandRegistry.definition(for: .command(id: CommandID.insertKanbanColumn))
        XCTAssertNotNil(def)
        XCTAssertEqual(def?.title, "Insert Kanban Column")
    }

    #if targetEnvironment(macCatalyst)
    func testWorkspaceNavigationPolicyPrecedenceWithBoardDefaultDisposition() {
        let selection = WorkspaceSidebarSelection.note(path: "work/item.md")

        // Plain click uses board default disposition
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [],
                defaultDisposition: .backgroundTab
            ),
            .backgroundTab
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [],
                defaultDisposition: .splitRight
            ),
            .splitRight
        )

        // Modifier clicks override board default disposition
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [.command, .option],
                defaultDisposition: .splitRight
            ),
            .newWindow
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [.command],
                defaultDisposition: .newWindow
            ),
            .backgroundTab
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [.shift],
                defaultDisposition: .backgroundTab
            ),
            .splitRight
        )

        // Explicit disposition overrides both modifiers and board default
        XCTAssertEqual(
            WorkspaceNavigationPolicy.resolve(
                selection: selection,
                surface: .kanban,
                modifiers: [.shift],
                explicitDisposition: .newWindow,
                defaultDisposition: .backgroundTab
            ),
            .newWindow
        )
    }

    func testBackgroundTabOpenFromKanbanLeavesInitiatingPaneFocused() {
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "work/board.md"))
        let initiatingTabID = controller.activeTabID
        let initiatingPaneID = controller.activePaneID

        let handled = WorkspaceNavigator.execute(
            selection: .note(path: "work/card-1.md"),
            disposition: .backgroundTab,
            sourcePaneID: initiatingPaneID,
            controller: controller,
            availableSize: CGSize(width: 1200, height: 800),
            openExternalURL: { _ in }
        )
        XCTAssertTrue(handled.didOpen)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.activeTabID, initiatingTabID, "Background tab open must leave initiating tab active")
        XCTAssertEqual(controller.activePaneID, initiatingPaneID, "Background tab open must leave initiating pane focused")

        // Also test nested child note open into split right, and fallback to new tab when container is too narrow
        let narrowHandled = WorkspaceNavigator.execute(
            selection: .note(path: "work/card-1/child.md"),
            disposition: .splitRight,
            sourcePaneID: initiatingPaneID,
            controller: controller,
            availableSize: CGSize(width: 320, height: 800),
            openExternalURL: { _ in }
        )
        XCTAssertTrue(narrowHandled.didOpen)
        XCTAssertEqual(controller.tabs.count, 3, "Split that cannot fit must fall back to a new tab")
    }
    #endif

    func testSegmentedKanbanColumnSectionAndPickerMountCleanly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("work/task.md", text: "---\nstatus: in-progress\n---\n# Ship Feature\n")
        store.edit("work/task/sub.md", text: "---\nstatus: review\n---\n# Subtask\n")
        let board = WorkspaceView(
            id: "work/board.md",
            title: "Sprint",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(
                columns: [
                    KanbanColumn(
                        id: "in-progress",
                        title: "In Progress",
                        color: .blue,
                        filter: FilterGroup(children: [
                            .rule(FilterRule(field: .property("status"), op: .equals, value: .string("in-progress")))
                        ])
                    )
                ],
                childNotes: .grouped,
                openTarget: .splitRight
            )
        )
        store.edit("work/board.md", text: ViewDocument.serialize(board))

        let section = SegmentedKanbanColumnSection(
            rawCode: "path: /work/board\ncolumn: in-progress",
            store: store,
            parentPath: "home.md",
            allowsEditing: true,
            onOpenPage: { _ in },
            onUpdateRawCode: { _ in },
            onDelete: {}
        )
        let (window, _) = mountInWindow(section, size: CGSize(width: 420, height: 500))
        defer { window.isHidden = true }

        let picker = KanbanColumnPickerSheet(
            store: store,
            initialBoardPath: nil,
            initialColumnID: nil,
            mode: .insert,
            onSelect: { _ in }
        )
        let (pickerWindow, _) = mountInWindow(picker, size: CGSize(width: 420, height: 640))
        defer { pickerWindow.isHidden = true }
    }

    private func collectChildViewControllers<T: UIViewController>(of type: T.Type, in root: UIViewController) -> [T] {
        var found: [T] = []
        if let match = root as? T {
            found.append(match)
        }
        for child in root.children {
            found.append(contentsOf: collectChildViewControllers(of: type, in: child))
        }
        return found
    }
}
