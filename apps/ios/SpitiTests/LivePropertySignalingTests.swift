import Combine
import NotesPeer
import XCTest
@testable import Spiti

@MainActor
final class LivePropertySignalingTests: XCTestCase {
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
            ["mosaico:unanswered-questions", "priority", "active_presence"]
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

        var objectWillChangeCount = 0
        var cancellables = Set<AnyCancellable>()
        store.objectWillChange.sink {
            objectWillChangeCount += 1
        }.store(in: &cancellables)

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

        XCTAssertEqual(objectWillChangeCount, 0, "Live property updates must never trigger global WorkspaceStore.objectWillChange")
        XCTAssertEqual(pathSignals, 1, "Coalesced live property delta must notify the mutated path once")
        let keyAfter = store.viewEvaluationKey(for: unrelatedView, liveSignalRevision: 99)
        XCTAssertEqual(keyBefore, keyAfter, "Views with no live dependencies must ignore liveSignalRevision")
    }
}
