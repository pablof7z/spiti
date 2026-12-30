import Combine
import NotesPeer
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
private final class InterrogateActiveStoreHolder: ObservableObject {
    @Published var store: WorkspaceStore
    init(store: WorkspaceStore) { self.store = store }
}

@MainActor
private struct InterrogateSwitchableSidebarHost: View {
    @ObservedObject var holder: InterrogateActiveStoreHolder

    var body: some View {
        WorkspaceSidebarOutlineView(
            tree: holder.store.sidebarTree,
            pinnedViewSummariesByPath: holder.store.sidebarPinnedViewSummariesByPath,
            pinnedViewSummariesPublisher: holder.store.pinnedViewSummariesSubject.eraseToAnyPublisher(),
            pinnedItems: holder.store.pinnedEntries(for: .default),
            selection: .constant(nil),
            expandedNodeIDs: .constant([]),
            onSelect: { _ in },
            onOpenPinned: { _ in },
            onSetPinned: { _, _ in },
            onCreateNote: { _ in },
            onDeleteNotes: { _ in },
            onMoveNode: { _, _, _ in }
        )
    }
}

@MainActor
final class LivePropertySignalingTests: XCTestCase {
    private func mountInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 480, height: 720)
    ) -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        return (window, host)
    }

    private func pumpRunLoop(_ host: UIViewController, seconds: TimeInterval = 0.08) {
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
    }

    private func collectSubviews<T: UIView>(ofType type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for child in root.subviews {
            result.append(contentsOf: collectSubviews(ofType: type, in: child))
        }
        return result
    }

    private func collectAccessibilityIdentifiers(in root: UIView) -> Set<String> {
        var ids = Set<String>()
        var stack: [UIView] = [root]
        while let v = stack.popLast() {
            if let id = v.accessibilityIdentifier, !id.isEmpty {
                ids.insert(id)
            }
            stack.append(contentsOf: v.subviews)
        }
        return ids
    }

    private func collectVisibleCellAccessibilityIdentifiers(in root: UIView) -> Set<String> {
        var ids = Set<String>()
        for cv in collectSubviews(ofType: UICollectionView.self, in: root) {
            cv.layoutIfNeeded()
            for cell in cv.visibleCells where !cell.isHidden && cell.alpha > 0.01 {
                if let id = cell.accessibilityIdentifier, !id.isEmpty {
                    ids.insert(id)
                }
            }
        }
        return ids
    }

    private func collectAccessibilityElements(in root: Any, visited: inout Set<ObjectIdentifier>) -> [NSObject] {
        var out: [NSObject] = []
        guard let obj = root as? NSObject else { return out }
        let oid = ObjectIdentifier(obj)
        guard visited.insert(oid).inserted else { return out }
        out.append(obj)
        if let view = obj as? UIView {
            for sub in view.subviews {
                out.append(contentsOf: collectAccessibilityElements(in: sub, visited: &visited))
            }
        }
        if let direct = obj.accessibilityElements {
            for el in direct {
                out.append(contentsOf: collectAccessibilityElements(in: el, visited: &visited))
            }
        }
        let count = obj.accessibilityElementCount()
        if count != NSNotFound && count > 0 {
            for idx in 0..<count {
                if let el = obj.accessibilityElement(at: idx) {
                    out.append(contentsOf: collectAccessibilityElements(in: el, visited: &visited))
                }
            }
        }
        return out
    }
    func testPathMetadataStoreReturnsExactPerPathChangedKeyDiffs() {
        var metadata = PathMetadataStore()

        let diff1 = metadata.replaceSource(.plugin("mosaico"), byPath: [
            "projects/spiti/a.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("false"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
            "projects/spiti/b.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("false"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
        ])
        XCTAssertEqual(diff1.changedKeysByPath, [
            "projects/spiti/a.md": ["mosaico:unanswered-questions"],
            "projects/spiti/b.md": ["mosaico:unanswered-questions"],
        ])

        // Re-applying identical values yields an empty diff.
        let diffSame = metadata.replaceSource(.plugin("mosaico"), byPath: [
            "projects/spiti/a.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("false"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
            "projects/spiti/b.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("false"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
        ])
        XCTAssertTrue(diffSame.isEmpty)

        // Flipping ONLY note A emits ONLY note A's key.
        let diffA = metadata.replaceSource(.plugin("mosaico"), byPath: [
            "projects/spiti/a.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
            "projects/spiti/b.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("false"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
        ])
        XCTAssertEqual(diffA.changedKeysByPath, [
            "projects/spiti/a.md": ["mosaico:unanswered-questions"],
        ])

        // Removing note B emits ONLY note B's removed keys.
        let removedKeys = metadata.removePath("projects/spiti/b.md")
        XCTAssertEqual(removedKeys, ["mosaico:unanswered-questions"])
    }

    func testViewLiveDependencyExtractsFilterSortKanbanRowPropertiesAndTodosScope() {
        // 1. Notes view scoped to /projects/spiti with filter, sort, and rowProperties.
        let scopedView = WorkspaceView(
            id: "/views/scoped.md",
            title: "Scoped",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti"))),
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            sort: SortSpec(clauses: [SortClause(key: .property("Priority"), direction: .ascending)]),
            viewAs: .notes,
            rowProperties: [.status, .custom("Active_Presence")]
        )
        let scopedDep = ViewLiveDependency.extract(from: scopedView)
        XCTAssertEqual(
            scopedDep.referencedPropertyKeys,
            ["mosaico:unanswered-questions", "priority", "active_presence", "status"]
        )
        XCTAssertFalse(scopedDep.dependsOnPresenceInfo)
        XCTAssertEqual(scopedDep.pathScopePrefixes, ["/projects/spiti"])

        // 2. Kanban view with column filter, column childPropertyKey, and presence rule.
        let kanbanView = WorkspaceView(
            id: "/views/board.md",
            title: "Board",
            filter: FilterGroup(match: .all, children: []),
            sort: .defaultRecent,
            viewAs: .kanban,
            kanbanConfig: KanbanBoardConfig(columns: [
                KanbanColumn(
                    title: "Needs Attention",
                    filter: FilterGroup(match: .all, children: [
                        .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
                        .rule(FilterRule(field: .presence, op: .exists)),
                    ]),
                    childPropertyKey: "Status"
                ),
            ])
        )
        let kanbanDep = ViewLiveDependency.extract(from: kanbanView)
        XCTAssertEqual(kanbanDep.referencedPropertyKeys, ["mosaico:unanswered-questions", "status"])
        XCTAssertTrue(kanbanDep.dependsOnPresenceInfo)
        XCTAssertNil(kanbanDep.pathScopePrefixes)

        // 3. Todos view MUST always have pathScopePrefixes == nil (linkedPropertyPath can escape scope).
        let todosView = WorkspaceView(
            id: "/views/todos.md",
            title: "Todos",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti"))),
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            sort: SortSpec(clauses: [SortClause(key: .lastPresence, direction: .descending)]),
            viewAs: .todos
        )
        let todosDep = ViewLiveDependency.extract(from: todosView)
        XCTAssertEqual(todosDep.referencedPropertyKeys, ["mosaico:unanswered-questions"])
        XCTAssertTrue(todosDep.dependsOnPresenceInfo)
        XCTAssertNil(todosDep.pathScopePrefixes)
    }

    func testSignalBusCoalescesAndRoutesOnlyToMatchingPathsAndViews() {
        let bus = LivePropertySignalBus()
        var cancellables = Set<AnyCancellable>()

        var pathACount = 0
        var pathBCount = 0
        var matchingViewCount = 0
        var unrelatedKeyViewCount = 0
        var outOfScopeViewCount = 0
        var noLiveDepViewCount = 0

        let matchingDep = ViewLiveDependency(
            referencedPropertyKeys: ["mosaico:unanswered-questions"],
            dependsOnPresenceInfo: false,
            pathScopePrefixes: ["/projects/spiti"]
        )
        let unrelatedKeyDep = ViewLiveDependency(
            referencedPropertyKeys: ["status"],
            dependsOnPresenceInfo: false,
            pathScopePrefixes: ["/projects/spiti"]
        )
        let outOfScopeDep = ViewLiveDependency(
            referencedPropertyKeys: ["mosaico:unanswered-questions"],
            dependsOnPresenceInfo: false,
            pathScopePrefixes: ["/projects/other"]
        )

        bus.publisher(forPath: "projects/spiti/a.md").sink { pathACount += 1 }.store(in: &cancellables)
        bus.publisher(forPath: "projects/spiti/b.md").sink { pathBCount += 1 }.store(in: &cancellables)
        bus.publisher(for: matchingDep).sink { matchingViewCount += 1 }.store(in: &cancellables)
        bus.publisher(for: unrelatedKeyDep).sink { unrelatedKeyViewCount += 1 }.store(in: &cancellables)
        bus.publisher(for: outOfScopeDep).sink { outOfScopeViewCount += 1 }.store(in: &cancellables)
        bus.publisher(for: .none).sink { noLiveDepViewCount += 1 }.store(in: &cancellables)

        // Rapid emissions within one runloop turn coalesce into a single delivery.
        bus.emit(path: "projects/spiti/a.md", changedKeys: ["mosaico:unanswered-questions"])
        bus.emit(path: "projects/spiti/a.md", changedKeys: ["active_presence"])
        bus.flushNow()

        XCTAssertEqual(pathACount, 1, "Rapid mutations in one turn must coalesce to 1 signal")
        XCTAssertEqual(pathBCount, 0, "Sibling path must receive 0 signals")
        XCTAssertEqual(matchingViewCount, 1, "Dependent View must receive 1 signal")
        XCTAssertEqual(unrelatedKeyViewCount, 0, "View referencing other keys must receive 0 signals")
        XCTAssertEqual(outOfScopeViewCount, 0, "View scoped to another prefix must receive 0 signals")
        XCTAssertEqual(noLiveDepViewCount, 0, "View with no live dependencies must receive 0 signals")
    }

    func testWorkspaceStoreLivePropertyMutationsAvoidGlobalObjectWillChangeAndScopePinnedViews() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/task.md", text: "---\nstatus: open\n---\n# Task\n")

        var observationInvalidated = false
        var cancellables = Set<AnyCancellable>()
        withObservationTracking {
            _ = store.paths
            _ = store.revisionTick
            _ = store.unseenPaths
            _ = store.propertyRegistry
        } onChange: {
            observationInvalidated = true
        }

        var pathSignals = 0
        store.livePropertySignalBus
            .publisher(forPath: "projects/spiti/task.md")
            .sink { pathSignals += 1 }
            .store(in: &cancellables)

        let unrelatedView = WorkspaceView(
            id: "/views/plain.md",
            title: "Plain",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/spiti"))),
            ]),
            viewAs: .notes
        )
        let keyBefore = store.viewEvaluationKey(for: unrelatedView, liveSignalRevision: 0)

        // Mutate presence + plugin live metadata; must NOT trigger WorkspaceStore.objectWillChange.
        store.updateGroupPresence(
            infoByPath: [:],
            activeByPath: [:],
            propertiesByPath: [
                "projects/spiti/task.md": [
                    "active_presence": PropertyObservation(raw: "true", propertyType: .boolean, provider: .presence)
                ]
            ]
        )
        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/spiti/task.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ]
        ])
        store.livePropertySignalBus.flushNow()

        XCTAssertFalse(observationInvalidated, "Live property updates must never invalidate global WorkspaceStore catalog observation")
        XCTAssertEqual(pathSignals, 1, "Coalesced live property delta must notify the mutated path once")
        let keyAfter = store.viewEvaluationKey(for: unrelatedView, liveSignalRevision: 99)
        XCTAssertEqual(keyBefore, keyAfter, "Views with no live dependencies must ignore liveSignalRevision")
    }

    func testInterrogate_PinnedViewSummaryRevertsLivePropertyUpdateAfterPinningUnrelatedNote() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/task.md", text: "# Live Task\n")
        store.edit("notes/unrelated.md", text: "# Unrelated Note\n")

        let attentionView = WorkspaceView(
            title: "Attention",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            viewAs: .notes,
            showMatchingCount: true
        )
        let viewPath = try store.createViewNote(attentionView, folder: "views", pinForMe: true)

        XCTAssertEqual(
            store.pinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount,
            0,
            "Precondition: pinned view starts at 0 matching notes"
        )

        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/spiti/task.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ]
        ])
        store.livePropertySignalBus.flushNow()

        XCTAssertEqual(
            store.pinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount,
            1,
            "Precondition: live property push updates pinned view summary to 1"
        )

        // Pin an unrelated regular note (not a View)
        try store.setPinned(true, path: "notes/unrelated.md", in: .default)

        let countAfterUnrelatedPin = store.pinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount
        XCTAssertEqual(
            countAfterUnrelatedPin,
            1,
            "Pinning an unrelated non-view note must not revert live-property pinned view summary count back to stale cachedViewSidebarSummaries"
        )
    }

    func testInterrogate_SidebarOutlineViewDropsLiveUpdatesAfterGroupSwitchAndLeaksOldStore() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let storeA = try WorkspaceStore(rootDirectory: dirA)
        let storeB = try WorkspaceStore(rootDirectory: dirB)
        storeA.edit("projects/spiti/a1.md", text: "# Task A1\n")
        storeA.edit("projects/spiti/a2.md", text: "# Task A2\n")
        storeB.edit("projects/spiti/b1.md", text: "# Task B1\n")

        let viewDef = WorkspaceView(
            title: "Attention",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            viewAs: .notes,
            showMatchingCount: true
        )
        let viewPathA = try storeA.createViewNote(viewDef, folder: "views", pinForMe: true)
        let viewPathB = try storeB.createViewNote(viewDef, folder: "views", pinForMe: true)
        XCTAssertEqual(viewPathA, viewPathB)

        _ = storeA.sidebarPinnedViewSummariesByPath
        _ = storeB.sidebarPinnedViewSummariesByPath

        let holder = InterrogateActiveStoreHolder(store: storeA)
        let (window, host) = mountInWindow(InterrogateSwitchableSidebarHost(holder: holder))
        defer { window.isHidden = true }

        func pinnedCellValue() -> String? {
            let cells = collectSubviews(ofType: UICollectionViewListCell.self, in: host.view)
            return cells.first(where: { $0.accessibilityIdentifier == "sidebar-pinned-\(viewPathB)" })?.accessibilityValue
        }

        XCTAssertEqual(pinnedCellValue(), "0 items", "Precondition: initial Group A sidebar shows 0 items")

        // Switch active group from storeA -> storeB without recreating WorkspaceSidebarOutlineView
        holder.store = storeB
        pumpRunLoop(host)
        XCTAssertEqual(pinnedCellValue(), "0 items", "Precondition: switched Group B sidebar starts at 0 items")

        // Emit live property update on Group B (storeB)
        storeB.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/spiti/b1.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ]
        ])
        storeB.livePropertySignalBus.flushNow()
        pumpRunLoop(host)
        let valueAfterGroupBUpdate = pinnedCellValue()

        // Emit live property update on OLD Group A (storeA) with 2 matching notes
        storeA.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/spiti/a1.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
            "projects/spiti/a2.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ],
        ])
        storeA.livePropertySignalBus.flushNow()
        pumpRunLoop(host)
        let valueAfterGroupALeak = pinnedCellValue()

        XCTAssertEqual(
            valueAfterGroupBUpdate,
            "1 items",
            "After switching groups, sidebar must subscribe to the new store's pinnedViewSummariesPublisher (got \(String(describing: valueAfterGroupBUpdate)))"
        )
        XCTAssertEqual(
            valueAfterGroupALeak,
            "1 items",
            "Old group's pinnedViewSummariesSubject must not overwrite the new group's sidebar cell (got \(String(describing: valueAfterGroupALeak)))"
        )
    }

    func testInterrogate_WorkspaceSearchViewStaysStaleWhenLivePropertiesChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/task.md", text: "# Live Search Target\n")

        let liveFilter = FilterGroup(match: .all, children: [
            .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
        ])
        let entry = RecentSearchEntry(
            summary: "Unanswered Questions is true",
            query: "",
            filter: liveFilter,
            sort: .defaultRecent,
            viewAs: .notes
        )
        store.recordRecentSearch(entry)

        let searchView = WorkspaceSearchView(
            store: store,
            query: .constant(""),
            selectedTags: .constant([]),
            onSelectPath: { _ in }
        )
        let (window, host) = mountInWindow(searchView)
        defer { window.isHidden = true }

        // Force UICollectionView (SwiftUI List) layout so recent search row materializes
        for cv in collectSubviews(ofType: UICollectionView.self, in: host.view) {
            cv.layoutIfNeeded()
        }
        pumpRunLoop(host, seconds: 0.12)

        func identifier(of obj: NSObject) -> String? {
            if let identifiable = obj as? UIAccessibilityIdentification,
               let id = identifiable.accessibilityIdentifier, !id.isEmpty {
                return id
            }
            if obj.responds(to: Selector(("accessibilityIdentifier"))),
               let id = obj.value(forKey: "accessibilityIdentifier") as? String, !id.isEmpty {
                return id
            }
            return nil
        }

        // Activate the saved recent search to install the live-property filter inside WorkspaceSearchView
        var visited = Set<ObjectIdentifier>()
        let elements = collectAccessibilityElements(in: host.view as Any, visited: &visited)
        let recentButton = elements.first { identifier(of: $0) == "recent-search-\(entry.id)" }
            ?? elements.first { ($0.accessibilityLabel ?? "").localizedCaseInsensitiveContains("unanswered") }
        XCTAssertNotNil(
            recentButton,
            "Precondition: recent search row should be mounted (recentSearches=\(store.recentSearches.count), labels=\(elements.compactMap(\.accessibilityLabel).prefix(20)))"
        )
        _ = recentButton?.accessibilityActivate()
        pumpRunLoop(host, seconds: 0.15)

        // Confirm recent search row is gone (meaning Search now has an active filter with 0 results)
        var visitedAfterTap = Set<ObjectIdentifier>()
        let elementsAfterTap = collectAccessibilityElements(in: host.view as Any, visited: &visitedAfterTap)
        let stillShowingRecent = elementsAfterTap.contains { identifier(of: $0) == "recent-search-\(entry.id)" }
        XCTAssertFalse(stillShowingRecent, "Precondition: activating recent search must enter active Search results mode")
        let idsBefore = collectVisibleCellAccessibilityIdentifiers(in: host.view)
        XCTAssertFalse(idsBefore.contains("search-result-projects/spiti/task.md"))

        // Now push live property making projects/spiti/task.md match the active Search filter
        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/spiti/task.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ]
        ])
        store.livePropertySignalBus.flushNow()
        pumpRunLoop(host, seconds: 0.12)

        // Confirm ViewEvaluator sees 1 match now
        let directEval = store.evaluateView(WorkspaceView(title: "Search", filter: liveFilter, viewAs: .notes))
        XCTAssertEqual(directEval.entries.map(\.path), ["projects/spiti/task.md"])

        // Assert WorkspaceSearchView updated its rendered results
        let idsAfter = collectVisibleCellAccessibilityIdentifiers(in: host.view)
        XCTAssertTrue(
            idsAfter.contains("search-result-projects/spiti/task.md"),
            "WorkspaceSearchView must re-evaluate and render matching results when live properties change (visible result cells: \(idsAfter.sorted()))"
        )
    }

    func testInterrogate_ViewLiveDependencyDropsRowPropertyStatus() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/a.md", text: "# Alpha\n")

        // Push a live "status" observation via presence/plugin metadata and prove notesRowMetadata displays it
        store.updateGroupPresence(
            infoByPath: [:],
            activeByPath: [:],
            propertiesByPath: [
                "projects/spiti/a.md": [
                    "status": PropertyObservation(raw: "live-blocked", propertyType: .string, provider: .presence)
                ]
            ]
        )
        let entry = try XCTUnwrap(store.index.entry(forPath: "projects/spiti/a.md"))
        let renderedMeta = store.notesRowMetadata(for: entry, selection: [.status], isUnread: false)
        XCTAssertEqual(renderedMeta.fields.map(\.text), ["live-blocked"], "Precondition: notesRowMetadata reads live 'status' observations for RowPropertyKey.status")

        let view = WorkspaceView(
            id: "/views/status-list.md",
            title: "Status List",
            filter: FilterGroup(),
            sort: .defaultRecent,
            viewAs: .notes,
            rowProperties: [.status]
        )
        let dep = ViewLiveDependency.extract(from: view)
        let delta = LivePropertyDelta(changedKeysByPath: ["projects/spiti/a.md": ["status"]])
        XCTAssertTrue(
            dep.referencedPropertyKeys.contains("status"),
            "ViewLiveDependency must include 'status' when view.rowProperties contains RowPropertyKey.status (got \(dep.referencedPropertyKeys))"
        )
        XCTAssertTrue(
            delta.intersects(dep),
            "LivePropertyDelta for 'status' must intersect View with rowProperties: [.status]"
        )
    }

    func testInterrogate_ViewLiveDependencyUnicodeCaseFoldMismatchDropsLiveSignals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/Straße/task.md", text: "# Strasse Task\n")

        let scopedView = WorkspaceView(
            id: "/views/strasse.md",
            title: "Strasse",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .path, op: .startsWith, value: .string("/projects/strasse"))),
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            viewAs: .notes
        )

        var signalCount = 0
        var cancellables = Set<AnyCancellable>()
        let dep = ViewLiveDependency.extract(from: scopedView)
        store.livePropertySignalBus
            .publisher(for: dep)
            .sink { signalCount += 1 }
            .store(in: &cancellables)

        store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: [
            "projects/Straße/task.md": [
                PathMetadataField(
                    key: "mosaico:unanswered-questions",
                    label: "Unanswered Questions",
                    value: .text("true"),
                    isReadOnly: true,
                    source: .plugin("mosaico")
                )
            ]
        ])
        store.livePropertySignalBus.flushNow()

        // Confirm ViewEvaluator matches projects/Straße/task.md under /projects/strasse
        let eval = store.evaluateView(scopedView)
        XCTAssertEqual(
            eval.entries.map(\.path),
            ["projects/Straße/task.md"],
            "Precondition: ViewEvaluator matches Unicode case-folded path projects/Straße/task.md under /projects/strasse"
        )

        XCTAssertEqual(
            signalCount,
            1,
            "LivePropertySignalBus must deliver scoped View signal for projects/Straße/task.md when ViewEvaluator matches it under /projects/strasse"
        )
    }

    func testInterrogate_ViewDetailViewDoesNotSyncStickyRetentionOnLiveSignalUpdates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("projects/spiti/a.md", text: "# Note Alpha\n")
        store.edit("projects/spiti/b.md", text: "# Note Beta\n")

        let viewDef = WorkspaceView(
            title: "Attention",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .property("mosaico:unanswered-questions"), op: .equals, value: .string("true"))),
            ]),
            viewAs: .notes
        )
        let viewPath = try store.createViewNote(viewDef, folder: "views", pinForMe: false)

        func setUnanswered(_ map: [String: String]) {
            var byPath: [String: [PathMetadataField]] = [:]
            for (path, val) in map {
                byPath[path] = [
                    PathMetadataField(
                        key: "mosaico:unanswered-questions",
                        label: "Unanswered Questions",
                        value: .text(val),
                        isReadOnly: true,
                        source: .plugin("mosaico")
                    )
                ]
            }
            store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: byPath)
            store.livePropertySignalBus.flushNow()
        }

        // Start with A matching, B not matching
        setUnanswered(["projects/spiti/a.md": "true", "projects/spiti/b.md": "false"])

        let detail = NavigationStack {
            ViewDetailView(
                store: store,
                sync: sync,
                path: viewPath,
                onOpenPage: { _ in },
                onOpenSubNote: nil,
                onJumpToHome: {},
                onOpenTagSearch: { _ in },
                onOpenTreeSheet: nil
            )
        }
        let (window, host) = mountInWindow(detail)
        defer { window.isHidden = true }

        let idsInitial = collectVisibleCellAccessibilityIdentifiers(in: host.view)
        XCTAssertTrue(idsInitial.contains("view-note-projects/spiti/a.md"), "Precondition: A initially visible (got \(idsInitial.sorted()))")
        XCTAssertFalse(idsInitial.contains("view-note-projects/spiti/b.md"), "Precondition: B initially absent")

        // Live push makes B match while ViewDetailView stays open
        setUnanswered(["projects/spiti/a.md": "true", "projects/spiti/b.md": "true"])
        pumpRunLoop(host, seconds: 0.12)

        let idsBoth = collectVisibleCellAccessibilityIdentifiers(in: host.view)
        XCTAssertTrue(idsBoth.contains("view-note-projects/spiti/a.md"), "Precondition: A visible after live push")
        XCTAssertTrue(idsBoth.contains("view-note-projects/spiti/b.md"), "Precondition: B visible after live push")

        // Now both A and B flip back to false; sticky retention should keep BOTH visible (dimmed)
        setUnanswered(["projects/spiti/a.md": "false", "projects/spiti/b.md": "false"])
        pumpRunLoop(host, seconds: 0.12)

        let idsAfterClear = collectVisibleCellAccessibilityIdentifiers(in: host.view)
        XCTAssertTrue(idsAfterClear.contains("view-note-projects/spiti/a.md"), "Precondition: A stays sticky-retained")
        XCTAssertTrue(
            idsAfterClear.contains("view-note-projects/spiti/b.md"),
            "Note B appeared live during the active ViewDetailView session and must be sticky-retained when its live property flips back (visible cells: \(idsAfterClear.sorted()))"
        )
    }

    func testInterrogate_FolderLinkListSortedByLivePropertyStaysStaleOnChildMutation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("projects/spiti/a.md", text: "# Alpha\n")
        store.edit("projects/spiti/b.md", text: "# Beta\n")
        store.edit("projects/spiti.md", text: "# Spiti\n\n- [Alpha](spiti/a.md)\n- [Beta](spiti/b.md)\n")

        try sync.setSharedPathFolderSort(
            SortSpec(key: .property("mosaico:unanswered-questions"), direction: .descending),
            for: SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: true, displayTitle: "Spiti")
        )

        func setUnanswered(_ map: [String: String]) {
            var byPath: [String: [PathMetadataField]] = [:]
            for (path, val) in map {
                byPath[path] = [
                    PathMetadataField(
                        key: "mosaico:unanswered-questions",
                        label: "Unanswered Questions",
                        value: .text(val),
                        isReadOnly: true,
                        source: .plugin("mosaico")
                    )
                ]
            }
            store.replacePluginMetadata(pluginID: "mosaico", byStoragePath: byPath)
            store.livePropertySignalBus.flushNow()
        }

        // Initially Alpha = true, Beta = false -> Alpha sorts before Beta
        setUnanswered(["projects/spiti/a.md": "true", "projects/spiti/b.md": "false"])

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: "projects/spiti.md",
                autoFocus: false,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let (window, host) = mountInWindow(screen)
        defer { window.isHidden = true }

        func displayedLinkTitles() -> [String] {
            let cells = collectSubviews(ofType: UICollectionViewListCell.self, in: host.view)
                .sorted { $0.convert($0.bounds, to: host.view).minY < $1.convert($1.bounds, to: host.view).minY }
            return cells.compactMap { cell in
                let labels = collectSubviews(ofType: UILabel.self, in: cell).compactMap(\.text)
                return labels.first(where: { $0 == "Alpha" || $0 == "Beta" })
            }
        }

        XCTAssertEqual(displayedLinkTitles(), ["Alpha", "Beta"], "Precondition: Alpha sorts first while Alpha=true, Beta=false")

        // Flip child notes: Alpha = false, Beta = true -> Beta must sort before Alpha
        setUnanswered(["projects/spiti/a.md": "false", "projects/spiti/b.md": "true"])
        pumpRunLoop(host, seconds: 0.12)

        XCTAssertEqual(
            displayedLinkTitles(),
            ["Beta", "Alpha"],
            "Folder link list sorted by live property must re-sort when child notes' live properties change"
        )
    }

    func testPatchSourceAndLivePluginPropertyIndexApplyIncrementalUpsertsAndRemovals() throws {
        var metadata = PathMetadataStore()
        let fieldA = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("true"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        let fieldB = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("false"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )

        let diff1 = metadata.patchSource(
            .plugin("mosaico"),
            upserts: ["projects/spiti/a.md": [fieldA], "projects/spiti/b.md": [fieldB]],
            removals: []
        )
        XCTAssertEqual(diff1.changedKeysByPath.count, 2)

        // Patching only a.md leaves b.md untouched and emits only a.md's key.
        let diff2 = metadata.patchSource(
            .plugin("mosaico"),
            upserts: ["projects/spiti/a.md": [fieldB]],
            removals: []
        )
        XCTAssertEqual(diff2.changedKeysByPath, [
            "projects/spiti/a.md": ["mosaico:unanswered-questions"]
        ])
        XCTAssertEqual(
            metadata.pluginProperties(forStoragePath: "projects/spiti/b.md")["mosaico:unanswered-questions"],
            "false"
        )

        // Removing b.md drops only b.md.
        let diff3 = metadata.patchSource(
            .plugin("mosaico"),
            upserts: [:],
            removals: ["projects/spiti/b.md"]
        )
        XCTAssertEqual(diff3.changedKeysByPath, [
            "projects/spiti/b.md": ["mosaico:unanswered-questions"]
        ])
        XCTAssertTrue(metadata.pluginProperties(forStoragePath: "projects/spiti/b.md").isEmpty)
        XCTAssertEqual(
            metadata.pluginProperties(forStoragePath: "projects/spiti/a.md")["mosaico:unanswered-questions"],
            "false"
        )

        // LivePluginPropertyIndex maintains mergedPropertiesByPath incrementally.
        var index = LivePluginPropertyIndex()
        let obsTrue = PropertyObservation(raw: "true", propertyType: .boolean, provider: .plugin)
        let obsFalse = PropertyObservation(raw: "false", propertyType: .boolean, provider: .plugin)
        XCTAssertTrue(index.patchPlugin(
            pluginID: "mosaico",
            upserts: ["a.md": ["mosaico:unanswered-questions": obsTrue]],
            removals: []
        ))
        XCTAssertEqual(index.mergedPropertiesByPath["a.md"]?["mosaico:unanswered-questions"]?.raw, "true")
        XCTAssertFalse(index.patchPlugin(
            pluginID: "mosaico",
            upserts: ["a.md": ["mosaico:unanswered-questions": obsTrue]],
            removals: []
        ))
        XCTAssertTrue(index.patchPlugin(
            pluginID: "mosaico",
            upserts: ["a.md": ["mosaico:unanswered-questions": obsFalse]],
            removals: []
        ))
        XCTAssertEqual(index.mergedPropertiesByPath["a.md"]?["mosaico:unanswered-questions"]?.raw, "false")
        XCTAssertTrue(index.patchPlugin(pluginID: "mosaico", upserts: [:], removals: ["a.md"]))
        XCTAssertNil(index.mergedPropertiesByPath["a.md"])
    }

    func testPatchOrEvaluateViewUpdatesSingleChangedNoteIncrementally() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-incremental-view-patch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/a.md", text: "# Alpha\n")
        store.edit("projects/spiti/b.md", text: "# Beta\n")

        let view = WorkspaceView(
            id: "views/unanswered.md",
            title: "Unanswered",
            filter: FilterGroup(
                id: "where",
                match: .all,
                children: [
                    .rule(FilterRule(
                        field: .property("mosaico:unanswered-questions"),
                        op: .equals,
                        value: .string("true")
                    ))
                ]
            ),
            sort: SortSpec(clauses: [SortClause(key: .title, direction: .ascending)]),
            viewAs: .notes
        )

        let baseline = store.evaluateView(view)
        XCTAssertTrue(baseline.entries.isEmpty)

        // Patch only a.md -> incremental patch adds a.md without full scan.
        let trueField = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("true"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        store.patchPluginMetadata(
            pluginID: "mosaico",
            upserts: ["projects/spiti/a.md": [trueField]],
            removals: []
        )
        let deltaAdd = LivePropertyDelta(changedKeysByPath: [
            "projects/spiti/a.md": ["mosaico:unanswered-questions"]
        ])
        let afterAdd = store.patchOrEvaluateView(previous: baseline, view: view, delta: deltaAdd)
        XCTAssertEqual(afterAdd.entries.map(\.path), ["projects/spiti/a.md"])
        XCTAssertEqual(afterAdd.matchingCount, 1)

        // Patch a.md to false -> incremental patch removes a.md.
        let falseField = PathMetadataField(
            key: "mosaico:unanswered-questions",
            label: "Unanswered Questions",
            value: .text("false"),
            isReadOnly: true,
            source: .plugin("mosaico")
        )
        store.patchPluginMetadata(
            pluginID: "mosaico",
            upserts: ["projects/spiti/a.md": [falseField]],
            removals: []
        )
        let afterRemove = store.patchOrEvaluateView(previous: afterAdd, view: view, delta: deltaAdd)
        XCTAssertTrue(afterRemove.entries.isEmpty)
        XCTAssertEqual(afterRemove.matchingCount, 0)
    }
}
