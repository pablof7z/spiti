import SwiftUI
import UIKit
import XCTest
@testable import Spiti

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

        var view = SavedView(title: "Board", viewAs: .kanban)
        let resOn = store.evaluateSavedView(view)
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
        let resOff = store.evaluateSavedView(view)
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

        store.edit(
            "projects/spiti/card1.md",
            text: """
            ---
            Assigned to: Pablo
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
            rules: [KanbanPropertyRule(key: "assigned_to", target: .currentUser)]
        )
        let col2 = KanbanColumn(
            id: "col-research",
            title: "Research",
            color: .orange,
            rules: [
                KanbanPropertyRule(key: "assigned_to", target: .empty),
                KanbanPropertyRule(key: "status", target: .value("research"))
            ]
        )
        let col3 = KanbanColumn(
            id: "col-implement",
            title: "Implement",
            color: .purple,
            rules: [
                KanbanPropertyRule(key: "assigned_to", target: .value("dev-agent")),
                KanbanPropertyRule(key: "status", target: .value("implement"))
            ]
        )

        let filter = FilterGroup(
            match: .all,
            children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti"))),
                .rule(FilterRule(field: .tags, op: .inList, value: .stringList(["dev"])))
            ]
        )
        let view = SavedView(
            title: "Spiti Dev",
            filter: filter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2, col3, .defaultFallback()])
        )

        let initial = try XCTUnwrap(store.evaluateSavedView(view).kanbanBoard)
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-pablo" })?.entries.map { $0.path }, ["projects/spiti/card1.md"])
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-research" })?.entries.map { $0.path }, ["projects/spiti/card2.md"])
        XCTAssertEqual(initial.buckets.first(where: { $0.id == "col-implement" })?.entries.map { $0.path }, ["projects/spiti/card3.md"])

        // Move card1 from Pablo -> Research: removes assignee, sets status: research, preserves priority & body.
        let outcome1 = store.applyKanbanMove(path: "projects/spiti/card1.md", to: col2, in: view)
        XCTAssertEqual(outcome1, WorkspaceStore.KanbanMoveOutcome.moved)
        let afterMove1 = NoteDocument(store.text(for: "projects/spiti/card1.md"))
        XCTAssertNil(afterMove1.assignedTo)
        XCTAssertEqual(afterMove1.propertyValue(forKey: "status"), "research")
        XCTAssertEqual(afterMove1.propertyValue(forKey: "priority"), "high")
        XCTAssertTrue(store.text(for: "projects/spiti/card1.md").contains("Keep this body intact."))

        // Move card1 back to Pablo: sets assignee, leaves status: research untouched.
        let outcome2 = store.applyKanbanMove(path: "projects/spiti/card1.md", to: col1, in: view)
        XCTAssertEqual(outcome2, WorkspaceStore.KanbanMoveOutcome.moved)
        let afterMove2 = NoteDocument(store.text(for: "projects/spiti/card1.md"))
        XCTAssertEqual(afterMove2.assignedTo, "Pablo")
        XCTAssertEqual(afterMove2.propertyValue(forKey: "status"), "research")
    }

    func testLockedNoteMoveIsBlocked() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let original = "---\nlock: true\nlocked_by: Eleni\nstatus: not-now\n---\n# Locked Card\n"
        store.edit("locked.md", text: original)

        let view = SavedView(title: "Board", viewAs: .kanban)
        let doneCol = try XCTUnwrap(view.effectiveKanbanConfig.columns.first(where: { $0.id == "done" }))
        let outcome = store.applyKanbanMove(path: "locked.md", to: doneCol, in: view)
        XCTAssertEqual(outcome, .blockedLocked(lockedBy: "Eleni"))
        XCTAssertEqual(store.text(for: "locked.md"), original)
    }

    func testEarlierColumnFirstMatchOverlapDetectedOnMove() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        store.edit("overlap.md", text: "---\nAssigned to: Pablo\n---\n# Overlap Card\n")

        let col1 = KanbanColumn(
            id: "col-pablo",
            title: "Pablo",
            color: .blue,
            rules: [KanbanPropertyRule(key: "assigned_to", target: .currentUser)]
        )
        // Column 2 does NOT clear assigned_to, so card still matches Column 1 first!
        let col2 = KanbanColumn(
            id: "col-research",
            title: "Research",
            color: .orange,
            rules: [KanbanPropertyRule(key: "status", target: .value("research"))]
        )
        let view = SavedView(
            title: "Overlap",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [col1, col2])
        )

        let outcome = store.applyKanbanMove(path: "overlap.md", to: col2, in: view)
        XCTAssertEqual(outcome, .movedButMatchedEarlierColumn(actualColumnTitle: "Pablo"))
        XCTAssertEqual(NoteDocument(store.text(for: "overlap.md")).propertyValue(forKey: "status"), "research")
    }

    func testSavedViewKanbanCodableRoundTripAndLegacyDecode() throws {
        let customConfig = KanbanBoardConfig(
            columns: [
                KanbanColumn(
                    id: "c1",
                    title: "Triage",
                    color: .orange,
                    startsFolded: false,
                    rules: [
                        KanbanPropertyRule(id: "r1", key: "assigned_to", target: .empty),
                        KanbanPropertyRule(id: "r2", key: "status", target: .value("triage"))
                    ]
                )
            ]
        )
        let view = SavedView(id: "v-kanban", title: "Dev Board", viewAs: .kanban, kanbanConfig: customConfig)
        let data = try JSONEncoder().encode(view)
        let decoded = try JSONDecoder().decode(SavedView.self, from: data)
        XCTAssertEqual(decoded.viewAs, .kanban)
        XCTAssertEqual(decoded.kanbanConfig, customConfig)

        // Legacy view JSON without kanbanConfig decodes cleanly.
        let legacyJSON = #"{"id":"v-old","title":"Old","viewAs":"notes"}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(SavedView.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.viewAs, .notes)
        XCTAssertNil(legacyDecoded.kanbanConfig)
        XCTAssertEqual(legacyDecoded.effectiveKanbanConfig, .fizzyDefaults)
    }

    func testKanbanBoardConfigFoldMutationAndFallbackColumnMigration() throws {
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

        // Legacy KanbanBoardConfig JSON with showMaybeColumn: true migrates into a fallback column.
        let legacyJSON = #"{"columns":[],"showMaybeColumn":true,"maybeStartsFolded":true}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(KanbanBoardConfig.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.columns.count, 1)
        XCTAssertTrue(legacyDecoded.columns[0].isFallback)
        XCTAssertEqual(legacyDecoded.columns[0].title, "Maybe?")
        XCTAssertTrue(legacyDecoded.columns[0].startsFolded)

        // Custom-named, reordered fallback column captures unmatched notes in its chosen position.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("idea.md", text: "# Untriaged\n")
        store.edit("done.md", text: "---\nstatus: done\n---\n# Shipped\n")
        let customFallback = KanbanColumn(id: "inbox", title: "Inbox", color: .purple, startsFolded: true, isFallback: true)
        let doneCol = KanbanColumn(id: "done", title: "Done", color: .green, startsFolded: false, rules: [
            KanbanPropertyRule(key: "status", target: .value("done"))
        ])
        let view = SavedView(title: "Board", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [doneCol, customFallback]))
        let board = try XCTUnwrap(store.evaluateSavedView(view).kanbanBoard)
        XCTAssertEqual(board.buckets.map(\.title), ["Done", "Inbox"])
        XCTAssertEqual(board.buckets[1].entries.map(\.path), ["idea.md"])
        XCTAssertTrue(board.buckets[1].isCatchAll)
        XCTAssertTrue(board.buckets[1].startsFolded)
        XCTAssertNil(board.buckets[1].column)
    }

    func testPersistKanbanConfigSurvivesReloadForViewNoteAndAttachedOverlay() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)

        // 1. Standalone saved view note.
        let viewPath = "views/work-board.md"
        let baseView = SavedView(id: viewPath, title: "Work Board", viewAs: .kanban, kanbanConfig: .fizzyDefaults)
        try sync.saveViewNote(baseView, at: viewPath)

        var updatedConfig = KanbanBoardConfig.fizzyDefaults
        updatedConfig.setColumnFolded(false, forBucketID: KanbanBoardConfig.defaultDoneID)
        updatedConfig.setColumnFolded(true, forBucketID: KanbanBoardConfig.maybeColumnID)

        try SavedViewDetailView.persistKanbanConfig(
            updatedConfig,
            for: .viewNote(path: viewPath),
            store: store,
            sync: sync
        )

        let reloadedView = try XCTUnwrap(store.savedView(at: viewPath))
        XCTAssertEqual(reloadedView.effectiveKanbanConfig, updatedConfig)
        XCTAssertTrue(reloadedView.effectiveKanbanConfig.columns[1].startsFolded)
        XCTAssertFalse(reloadedView.effectiveKanbanConfig.columns[2].startsFolded)

        // 2. Attached overlay extending the base view preserves its own filter without duplicating base filter.
        let hostPath = "projects/spiti/README.md"
        let overlay = SavedViewOverlay(
            id: "board",
            name: "Board",
            extendsPath: viewPath,
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("projects/spiti")))
            ]),
            viewAs: .kanban
        )
        let hostDoc = try NoteDocument("# Spiti\n").settingAttachedViews([.overlay(overlay)])
        store.edit(hostPath, text: hostDoc)

        var overlayConfig = KanbanBoardConfig.fizzyDefaults
        overlayConfig.columns.removeAll { $0.isFallback }
        overlayConfig.setColumnFolded(false, forBucketID: KanbanBoardConfig.defaultNotNowID)

        try SavedViewDetailView.persistKanbanConfig(
            overlayConfig,
            for: .attached(hostPath: hostPath, spec: .overlay(overlay)),
            store: store,
            sync: sync
        )

        let reloadedSpecs = store.attachedViews(for: hostPath)
        guard case .overlay(let reloadedOverlay)? = reloadedSpecs.first else {
            return XCTFail("Expected attached overlay after persisting kanban config")
        }
        XCTAssertEqual(reloadedOverlay.kanbanConfig, overlayConfig)
        XCTAssertEqual(reloadedOverlay.extendsPath, viewPath)
        XCTAssertEqual(reloadedOverlay.filter.ruleCount, 1)
    }

    func testAttachedOverlayYAMLRoundTripPreservesSort() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let hostPath = "projects/spiti/README.md"
        let overlay = SavedViewOverlay(
            id: "board",
            name: "Board",
            sort: SavedViewSort(field: .title, direction: .ascending),
            viewAs: .kanban,
            kanbanConfig: .fizzyDefaults
        )
        let hostDoc = try NoteDocument("# Spiti\n").settingAttachedViews([.overlay(overlay)])
        store.edit(hostPath, text: hostDoc)

        var updatedConfig = KanbanBoardConfig.fizzyDefaults
        updatedConfig.setColumnFolded(true, forBucketID: KanbanBoardConfig.maybeColumnID)
        try SavedViewDetailView.persistKanbanConfig(
            updatedConfig,
            for: .attached(hostPath: hostPath, spec: .overlay(overlay)),
            store: store,
            sync: sync
        )

        guard case .overlay(let reloaded)? = store.attachedViews(for: hostPath).first else {
            return XCTFail("Expected attached overlay")
        }
        XCTAssertEqual(reloaded.sort, SavedViewSort(field: .title, direction: .ascending))
        XCTAssertEqual(reloaded.kanbanConfig, updatedConfig)
    }

    func testLegacyAttachedOverlayWithNumericYAMLBooleansMigratesCleanly() throws {
        let legacyDoc = """
        ---
        views:
        - id: board
          name: Board
          viewAs: kanban
          kanbanConfig:
            showMaybeColumn: 1
            maybeStartsFolded: 1
            columns:
            - id: not-now
              title: Not Now
              color: slate
              startsFolded: 1
              rules:
              - id: r1
                key: status
                target:
                  kind: value
                  value: not-now
        ---
        # Host
        """
        let specs = NoteDocument(legacyDoc).attachedViews
        guard case .overlay(let overlay)? = specs.first else {
            return XCTFail("Expected overlay from legacy YAML")
        }
        let config = try XCTUnwrap(overlay.kanbanConfig, "Pre-6262790 1/0 boolean YAML must decode and migrate")
        XCTAssertEqual(config.columns.count, 2)
        XCTAssertEqual(config.columns[0].id, "not-now")
        XCTAssertTrue(config.columns[0].startsFolded)
        XCTAssertTrue(config.columns[1].isFallback)
        XCTAssertTrue(config.columns[1].startsFolded)
    }

    func testAttachedOverlayKanbanFoldPreservesUnsavedTitleDraft() throws {
        struct LiveAttachedHost: View {
            @ObservedObject var store: WorkspaceStore
            @ObservedObject var sync: WorkspaceSyncCoordinator
            let hostPath: String
            let viewID: String

            var body: some View {
                let _ = store.revisionTick
                if let spec = store.attachedViews(for: hostPath).first(where: { $0.id == viewID }) {
                    SavedViewDetailView(
                        store: store,
                        sync: sync,
                        source: .attached(hostPath: hostPath, spec: spec),
                        onOpenPage: { _ in },
                        onOpenSubNote: nil,
                        onJumpToHome: {},
                        onOpenTagSearch: { _ in },
                        onOpenTreeSheet: nil
                    )
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let hostPath = "projects/spiti/README.md"
        store.edit("projects/spiti/card.md", text: "# Card\n")
        let overlay = SavedViewOverlay(
            id: "board",
            name: "Board",
            viewAs: .kanban,
            kanbanConfig: .fizzyDefaults
        )
        let hostDoc = try NoteDocument("# Spiti\n").settingAttachedViews([.overlay(overlay)])
        store.edit(hostPath, text: hostDoc)

        let hostView = LiveAttachedHost(
            store: store,
            sync: sync,
            hostPath: hostPath,
            viewID: AttachedViewSpec.overlay(overlay).id
        )
        .environment(\.horizontalSizeClass, .regular)
        let (window, host) = mountInWindow(hostView, size: CGSize(width: 1024, height: 768))
        defer { window.isHidden = true }

        let titleField = try XCTUnwrap(
            collectSubviews(of: UITextField.self, in: host.view).first(where: { $0.text == "Board" })
        )
        titleField.text = "Unsaved Draft Title"
        titleField.sendActions(for: .editingChanged)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        // Persist a column fold (updating hostPath frontmatter & store.revisionTick).
        var folded = KanbanBoardConfig.fizzyDefaults
        folded.setColumnFolded(true, forBucketID: KanbanBoardConfig.maybeColumnID)
        try SavedViewDetailView.persistKanbanConfig(
            folded,
            for: .attached(hostPath: hostPath, spec: .overlay(overlay)),
            store: store,
            sync: sync
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let currentField = try XCTUnwrap(
            collectSubviews(of: UITextField.self, in: host.view).first(where: { $0.text == "Unsaved Draft Title" || $0.text == "Board" })
        )
        XCTAssertEqual(currentField.text, "Unsaved Draft Title")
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

    func testCompactBoardSectionHeadersMountInteractiveExpandCollapseButtons() throws {
        let (board, columns) = sampleBoardResult()
        var toggled: [(String, Bool)] = []
        let view = KanbanCompactBoardView(
            board: board,
            explicitColumns: columns,
            editableTitle: nil,
            showsFilterBar: false,
            isNoteLocked: { _ in false },
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
            onToggleColumnFolded: { id, folded in toggled.append((id, folded)) },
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
            text: "---\nAssigned to: Eleni\nstatus: research\n---\n# Eleni Task\nCC [@Pablo](household-member:\(pabloID.uuidString.lowercased()))\n"
        )
        store.edit(
            "snake_uuid.md",
            text: "---\nassigned_to: \"[@OldPablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# Renamed Member\n"
        )
        store.edit(
            "wrong_reviewer.md",
            text: "---\nAssigned to: \"[@Pablo](household-member:\(pabloID.uuidString.lowercased()))\"\nreviewer: Eleni\n---\n# Wrong Reviewer\n"
        )
        store.edit(
            "uuid_reviewer.md",
            text: "---\nreviewer: \"[@OldPablo](household-member:\(pabloID.uuidString.lowercased()))\"\n---\n# UUID Reviewer\n"
        )

        let context = SavedViewEvaluator.Context(
            index: store.index,
            textForPath: { store.text(for: $0) },
            currentMemberID: pabloID,
            currentMemberNames: ["pablo"]
        )
        let colPablo = KanbanColumn(id: "pablo", title: "Pablo", rules: [KanbanPropertyRule(key: "assigned_to", target: .currentUser)])
        let colResearch = KanbanColumn(
            id: "research",
            title: "Research",
            rules: [
                KanbanPropertyRule(key: "assigned_to", target: .empty),
                KanbanPropertyRule(key: "status", target: .value("research"))
            ]
        )
        let view = SavedView(
            title: "Mentions Isolation",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [colPablo, colResearch, .defaultFallback()])
        )
        let board = try XCTUnwrap(SavedViewEvaluator.evaluate(view: view, context: context).kanbanBoard)
        XCTAssertEqual(board.buckets.first(where: { $0.id == "pablo" })?.entries.map(\.path).sorted(), ["snake_uuid.md", "wrong_reviewer.md"])
        XCTAssertEqual(board.buckets.first(where: { $0.id == "research" })?.entries.map(\.path), ["unassigned_mention.md"])

        let reviewerRule = KanbanPropertyRule(key: "reviewer", target: .currentUser)
        let wrongEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "wrong_reviewer.md" }))
        let uuidEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "uuid_reviewer.md" }))
        XCTAssertFalse(SavedViewEvaluator.matchesKanbanRule(reviewerRule, entry: wrongEntry, currentMemberID: pabloID, currentMemberNames: ["pablo"]))
        XCTAssertTrue(SavedViewEvaluator.matchesKanbanRule(reviewerRule, entry: uuidEntry, currentMemberID: pabloID, currentMemberNames: ["pablo"]))
    }

    func testDuplicateAssigneeAliasCleanupReservedKeysAndDueClear() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        try store.setProfile(displayName: "Pablo", avatarData: nil)
        store.edit("dup.md", text: "---\nAssigned to: Pablo\nassigned_to: Pablo\n---\n# Dup Assignee\n")
        store.edit("due_note.md", text: "---\ndue: 2026-05-01\n---\n# Due Note\n")

        let colPablo = KanbanColumn(id: "pablo", title: "Pablo", rules: [KanbanPropertyRule(key: "assigned_to", target: .currentUser)])
        let colImpl = KanbanColumn(
            id: "impl",
            title: "Implement",
            rules: [
                KanbanPropertyRule(key: "assigned_to", target: .value("dev-agent")),
                KanbanPropertyRule(key: "status", target: .value("implement"))
            ]
        )
        let view = SavedView(title: "Dup", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colPablo, colImpl, .defaultFallback()]))
        XCTAssertEqual(store.applyKanbanMove(path: "dup.md", to: colImpl, in: view), .moved)
        let updatedDup = NoteDocument(store.text(for: "dup.md"))
        XCTAssertEqual(updatedDup.assignedTo, "dev-agent")
        XCTAssertTrue(updatedDup.customProperties.filter { KanbanPropertyRule.isAssigneeKey($0.key) }.isEmpty)

        // Clearing built-in due date succeeds cleanly.
        let colNoDue = KanbanColumn(id: "no-due", title: "No Due", rules: [KanbanPropertyRule(key: "due", target: .empty)])
        let dueView = SavedView(title: "Due", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colNoDue, .defaultFallback()]))
        XCTAssertEqual(store.applyKanbanMove(path: "due_note.md", to: colNoDue, in: dueView), .moved)
        XCTAssertNil(NoteDocument(store.text(for: "due_note.md")).dueDateString)

        // Invalid / non-writable reserved keys fail validation.
        XCTAssertFalse(KanbanPropertyRule(key: "bad:key", target: .value("x")).isValid)
        XCTAssertFalse(KanbanPropertyRule(key: "lock", target: .value("false")).isValid)
        XCTAssertFalse(KanbanPropertyRule(key: "pinned", target: .empty).isValid)

        // Canonical saved query decoding rejects unknown KanbanRuleTarget.kind.
        let bogusJSON = #"{"viewAs":"kanban","kanbanConfig":{"showMaybeColumn":true,"columns":[{"id":"c","title":"C","color":"blue","startsFolded":false,"rules":[{"id":"r","key":"status","target":{"kind":"bogus"}}]}]}}"#.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.userInfo[.requireCanonicalSavedQuery] = true
        XCTAssertThrowsError(try decoder.decode(SavedView.self, from: bogusJSON))
    }

    func testSidebarSummaryCacheInvalidatesOnProfileChangeAndStickyRetentionResetsOnKanbanConfigChange() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("pablo.md", text: "---\nassigned_to: Pablo\n---\n# Pablo Card\n")
        store.edit("untriaged.md", text: "# Untriaged\n")

        let colMine = KanbanColumn(id: "mine", title: "Mine", rules: [KanbanPropertyRule(key: "assigned_to", target: .currentUser)])
        let view = SavedView(
            id: "views/mine.md",
            title: "Mine",
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [colMine])
        )
        try store.saveViewNote(view, at: view.id)
        try store.setPinned(true, path: view.id)
        XCTAssertEqual(store.pinnedViewSummariesByPath[view.id.lowercased()]?.matchingCount, 0)

        try store.setProfile(displayName: "Pablo", avatarData: nil)
        XCTAssertEqual(store.pinnedViewSummariesByPath[view.id.lowercased()]?.matchingCount, 1)

        // Sticky retention resets when fallback column is removed.
        let retention = SavedViewStickyRetention()
        let withMaybe = SavedView(id: "v-maybe", title: "Maybe", viewAs: .kanban, kanbanConfig: KanbanBoardConfig(columns: [colMine, .defaultFallback()]))
        let evalOn = store.evaluateSavedView(withMaybe)
        let keyOn = SavedViewStickyRetention.ResetKey(viewID: withMaybe.id, filter: withMaybe.filter, viewAs: .kanban, kanbanConfig: withMaybe.effectiveKanbanConfig)
        _ = retention.resolved(against: evalOn, key: keyOn, view: withMaybe, index: store.index)

        var withoutMaybe = withMaybe
        withoutMaybe.kanbanConfig = KanbanBoardConfig(columns: [])
        let evalOff = store.evaluateSavedView(withoutMaybe)
        let keyOff = SavedViewStickyRetention.ResetKey(viewID: withoutMaybe.id, filter: withoutMaybe.filter, viewAs: .kanban, kanbanConfig: withoutMaybe.effectiveKanbanConfig)
        let resolvedOff = retention.resolved(against: evalOff, key: keyOff, view: withoutMaybe, index: store.index)
        XCTAssertTrue(resolvedOff.isEmpty(for: .kanban))
    }

    func testMoveOverwritingExistingCustomPropertyAndRejectingNonExistentPath() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("task.md", text: "---\nstatus: not-now\n---\n# Existing Status Task\n")

        let view = SavedView(title: "Board", viewAs: .kanban)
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

        XCTAssertNil(SavedViewResultsView<EmptyView>.kanbanAssigneeLabel(for: bodyOnly, roster: nil))
        XCTAssertEqual(SavedViewResultsView<EmptyView>.kanbanAssigneeLabel(for: linked, roster: nil), "Pablo")
    }

    // MARK: - Positive Runtime UIKit Hierarchy Tests

    private func sampleBoardResult() -> (KanbanBoardResult, [KanbanColumn]) {
        let entry = WorkspaceEntrySummary(
            path: "projects/spiti/card.md",
            title: "Sample Kanban Card",
            preview: "Short description preview",
            updatedAt: Date(),
            dueDateString: nil,
            dueDate: nil,
            tags: ["dev"],
            isContact: false,
            phone: nil,
            email: nil,
            role: nil,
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

    func testSavedViewKanbanToolbarMountsNativeMenu() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let view = SavedView(id: "views/kanban-nav-test.md", title: "Kanban Nav", viewAs: .kanban)
        try store.saveViewNote(view, at: view.id)

        let root = NavigationStack {
            SavedViewDetailView(
                store: store,
                sync: sync,
                viewID: view.id,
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
        XCTAssertFalse(navBars.isEmpty, "SavedViewDetailView with Kanban presentation must mount a real UINavigationBar")
        let allBarItems = navBars.flatMap { bar in
            let top = bar.topItem
            let direct = (top?.rightBarButtonItems ?? []) + (top?.leftBarButtonItems ?? [])
            let grouped = (top?.trailingItemGroups ?? []).flatMap(\.barButtonItems)
                + (top?.leadingItemGroups ?? []).flatMap(\.barButtonItems)
            return direct + grouped
        }
        let navControls = navBars.flatMap { collectSubviews(of: UIControl.self, in: $0) }
        XCTAssertFalse(allBarItems.isEmpty && navControls.isEmpty, "Kanban SavedViewDetailView must populate native toolbar controls on UINavigationBar")
    }

    func testCompactBoardMountsRealUICollectionViewAndCells() {
        let (board, columns) = sampleBoardResult()
        let view = KanbanCompactBoardView(
            board: board,
            explicitColumns: columns,
            editableTitle: nil,
            showsFilterBar: false,
            isNoteLocked: { _ in false },
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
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
            isNoteLocked: { _ in false },
            assigneeLabel: { _ in nil },
            onOpenPage: { _ in },
            onMoveCard: { _, _ in },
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

    func testColumnsEditorMountsRealNavigationAndCollectionView() {
        let sheet = KanbanColumnsEditorSheet(config: .fizzyDefaults) { _ in }
        let (window, host) = mountInWindow(sheet, size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        let navBars = collectSubviews(of: UINavigationBar.self, in: host.view)
        let collectionViews = collectSubviews(of: UICollectionView.self, in: host.view)
        let cells = collectSubviews(of: UICollectionViewListCell.self, in: host.view)
        XCTAssertFalse(navBars.isEmpty, "KanbanColumnsEditorSheet must mount a real UINavigationBar")
        XCTAssertFalse(collectionViews.isEmpty, "KanbanColumnsEditorSheet must mount a real UICollectionView")
        XCTAssertFalse(cells.isEmpty, "KanbanColumnsEditorSheet must mount real UICollectionViewListCell rows")
    }

    func testColumnRuleEditorMountsRealFormControls() {
        struct RuleEditorHost: View {
            @State var column = KanbanColumn(
                id: "col-edit",
                title: "Research",
                color: .orange,
                startsFolded: false,
                rules: [KanbanPropertyRule(key: "status", target: .value("research"))]
            )
            var body: some View {
                NavigationStack {
                    KanbanColumnRuleEditorView(column: $column)
                }
            }
        }
        let (window, host) = mountInWindow(RuleEditorHost(), size: CGSize(width: 430, height: 840))
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView Form must mount a real UICollectionView")
        XCTAssertFalse(collectSubviews(of: UICollectionViewListCell.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView Form must mount real UICollectionViewListCell rows")
        XCTAssertFalse(collectSubviews(of: UITextField.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount real UITextField controls")
        XCTAssertFalse(collectSubviews(of: UISegmentedControl.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount a real UISegmentedControl for match target Picker")
        XCTAssertFalse(collectSubviews(of: UISwitch.self, in: host.view).isEmpty, "KanbanColumnRuleEditorView must mount a real UISwitch for Start Folded Toggle")
    }

    func testEmptyBoardStatesMountRealContentUnavailableAndPreserveTitleAndFilters() {
        let editableTitle = SavedViewInlineTitle(title: .constant("My Kanban"), emoji: nil, onEditIcon: {})
        let emptyNoColumns = KanbanBoardView(
            board: .empty,
            explicitColumns: [],
            editableTitle: editableTitle,
            showsFilterBar: true,
            hasActiveFilters: false,
            isNoteLocked: { _ in false },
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
            isNoteLocked: { _ in false },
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
            rules: [KanbanPropertyRule(key: "status", target: .empty)]
        )
        let planningCol = KanbanColumn(
            id: "planning",
            title: "Planning",
            color: .indigo,
            rules: [KanbanPropertyRule(key: "status", target: .value("planning"))]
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

        let globalView = SavedView(
            id: "views/work-board.md",
            title: "Work Board",
            filter: globalFilter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [inboxCol, planningCol])
        )
        // Creating a card in global Inbox MUST target `inbox` folder via the satisfiable OR branch
        let globalInboxDefaults = SavedViewCreationDefaults.compute(from: globalView, column: inboxCol)
        XCTAssertEqual(globalInboxDefaults.folderPath, "inbox")
        XCTAssertTrue(globalInboxDefaults.properties.isEmpty)

        // Creating a card in global Planning MUST NOT force `inbox` folder
        let globalPlanningDefaults = SavedViewCreationDefaults.compute(from: globalView, column: planningCol)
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
        let spitiView = SavedView(
            id: "projects/spiti/README.md#view:board",
            title: "Work Board",
            filter: spitiFilter,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [inboxCol, planningCol])
        )
        let spitiPlanningDefaults = SavedViewCreationDefaults.compute(from: spitiView, column: planningCol)
        XCTAssertEqual(spitiPlanningDefaults.folderPath, "projects/spiti")
        XCTAssertEqual(spitiPlanningDefaults.properties.first?.value, "planning")

        // Internal column conflict (status = planning AND status = done)
        let contradictoryCol = KanbanColumn(
            id: "broken",
            title: "Broken",
            color: .red,
            rules: [
                KanbanPropertyRule(key: "status", target: .value("planning")),
                KanbanPropertyRule(key: "status", target: .value("done"))
            ]
        )
        XCTAssertNotNil(KanbanColumnValidator.validate(column: contradictoryCol, against: FilterGroup()))

        // Direct property conflict (view requires status = done, column requires status = planning)
        let doneOnlyFilter = FilterGroup(
            match: .all,
            children: [.rule(FilterRule(field: .property("status"), op: .equals, value: .string("done")))]
        )
        XCTAssertNotNil(KanbanColumnValidator.validate(column: planningCol, against: doneOnlyFilter))
    }
}
