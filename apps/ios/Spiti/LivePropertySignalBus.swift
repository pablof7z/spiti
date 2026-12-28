import Combine
import Foundation
import NotesPeer

/// Live-property and presence dependencies extracted from a `WorkspaceView` for scoped invalidation.
struct ViewLiveDependency: Equatable, Hashable, Sendable {
    let referencedPropertyKeys: Set<String>
    let dependsOnPresenceInfo: Bool
    /// Normalized lowercase absolute logical path prefixes (e.g. `["/projects/spiti"]`), or `nil`
    /// when unscoped (including `.todos` views where `linkedPropertyPath` can escape scope).
    let pathScopePrefixes: [String]?

    static let none = ViewLiveDependency(
        referencedPropertyKeys: [],
        dependsOnPresenceInfo: false,
        pathScopePrefixes: nil
    )

    var hasLiveDependencies: Bool {
        !referencedPropertyKeys.isEmpty || dependsOnPresenceInfo
    }

    static func extract(from view: WorkspaceView) -> ViewLiveDependency {
        var keys = Set<String>()
        var dependsOnPresence = false

        func visitFilter(_ group: FilterGroup) {
            for node in group.children {
                switch node {
                case .rule(let rule):
                    switch rule.field {
                    case .property(let key):
                        let normalized = PropertySchema.normalizeKey(key)
                        if !normalized.isEmpty {
                            keys.insert(normalized)
                        }
                    case .presence, .lastPresence:
                        dependsOnPresence = true
                    default:
                        break
                    }
                case .group(let nested):
                    visitFilter(nested)
                }
            }
        }

        visitFilter(view.filter)

        for clause in view.sort.clauses {
            switch clause.key {
            case .property(let key):
                let normalized = PropertySchema.normalizeKey(key)
                if !normalized.isEmpty {
                    keys.insert(normalized)
                }
            case .lastPresence:
                dependsOnPresence = true
            default:
                break
            }
        }

        if view.viewAs == .kanban {
            for column in view.effectiveKanbanConfig.columns {
                visitFilter(column.filter)
                if let childKey = column.childPropertyKey {
                    let normalized = PropertySchema.normalizeKey(childKey)
                    if !normalized.isEmpty {
                        keys.insert(normalized)
                    }
                }
            }
        }

        if let rowProperties = view.rowProperties {
            for rowProp in rowProperties {
                if rowProp == .status {
                    keys.insert("status")
                } else if let custom = rowProp.customName {
                    let normalized = PropertySchema.normalizeKey(custom)
                    if !normalized.isEmpty {
                        keys.insert(normalized)
                    }
                }
            }
        }

        let pathScopePrefixes: [String]?
        if view.viewAs == .todos {
            pathScopePrefixes = nil
        } else {
            pathScopePrefixes = extractPathScopePrefixes(from: view.filter)
        }

        return ViewLiveDependency(
            referencedPropertyKeys: keys,
            dependsOnPresenceInfo: dependsOnPresence,
            pathScopePrefixes: pathScopePrefixes
        )
    }

    static func forSort(_ sort: SortSpec) -> ViewLiveDependency {
        var keys = Set<String>()
        var dependsOnPresence = false
        for clause in sort.clauses {
            switch clause.key {
            case .property(let key):
                let normalized = PropertySchema.normalizeKey(key)
                if !normalized.isEmpty { keys.insert(normalized) }
            case .lastPresence:
                dependsOnPresence = true
            default:
                break
            }
        }
        return ViewLiveDependency(
            referencedPropertyKeys: keys,
            dependsOnPresenceInfo: dependsOnPresence,
            pathScopePrefixes: nil
        )
    }

    private static func extractPathScopePrefixes(from group: FilterGroup) -> [String]? {
        guard group.match == .all else { return nil }
        var narrowest: [String]?
        for node in group.children {
            guard case .rule(let rule) = node,
                  rule.field == .path,
                  rule.op == .startsWith || rule.op == .inList || rule.op == .equals else {
                continue
            }
            let rawValues: [String]
            switch rule.value {
            case .string(let s):
                rawValues = [s]
            case .stringList(let list):
                rawValues = list
            case .boundedPaths(let bounded):
                rawValues = bounded.paths
            default:
                continue
            }
            var normalized: [String] = []
            var allAbsolute = !rawValues.isEmpty
            for raw in rawValues {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("/") else {
                    allAbsolute = false
                    break
                }
                let comparisonKey = WorkspaceSearchIndex.pathComparisonKey(trimmed)
                if !comparisonKey.isEmpty {
                    normalized.append(comparisonKey)
                }
            }
            if allAbsolute && !normalized.isEmpty {
                let unique = Array(Set(normalized)).sorted()
                if narrowest == nil || unique.count < narrowest!.count {
                    narrowest = unique
                }
            }
        }
        return narrowest
    }
}

/// Exact delta emitted when one or more live properties or presence info change.
struct LivePropertyDelta: Equatable, Sendable {
    /// Lowercased storage path -> normalized property keys that changed.
    var changedKeysByPath: [String: Set<String>] = [:]
    /// Lowercased storage paths whose `NotePresenceInfo` changed (for `.presence` / `.lastPresence`).
    var presenceInfoChangedPaths: Set<String> = []

    static let empty = LivePropertyDelta()

    var isEmpty: Bool {
        changedKeysByPath.isEmpty && presenceInfoChangedPaths.isEmpty
    }

    mutating func merge(_ other: LivePropertyDelta) {
        for (path, keys) in other.changedKeysByPath {
            changedKeysByPath[path, default: []].formUnion(keys)
        }
        presenceInfoChangedPaths.formUnion(other.presenceInfoChangedPaths)
    }

    func intersects(_ dependency: ViewLiveDependency) -> Bool {
        if dependency.dependsOnPresenceInfo && !presenceInfoChangedPaths.isEmpty {
            if let prefixes = dependency.pathScopePrefixes {
                if presenceInfoChangedPaths.contains(where: { Self.matchesAnyPrefix($0, prefixes: prefixes) }) {
                    return true
                }
            } else {
                return true
            }
        }
        guard !dependency.referencedPropertyKeys.isEmpty, !changedKeysByPath.isEmpty else {
            return false
        }
        for (path, keys) in changedKeysByPath {
            if let prefixes = dependency.pathScopePrefixes,
               !Self.matchesAnyPrefix(path, prefixes: prefixes) {
                continue
            }
            if !keys.isDisjoint(with: dependency.referencedPropertyKeys) {
                return true
            }
        }
        return false
    }

    func affectsPath(_ rawPath: String) -> Bool {
        let lower = rawPath.lowercased()
        return changedKeysByPath[lower] != nil || presenceInfoChangedPaths.contains(lower)
    }

    private static func matchesAnyPrefix(_ lowerStoragePath: String, prefixes: [String]) -> Bool {
        let withSlash = lowerStoragePath.hasPrefix("/") ? lowerStoragePath : "/\(lowerStoragePath)"
        let normalized = WorkspaceSearchIndex.pathComparisonKey(withSlash)
        for prefix in prefixes {
            if prefix == "/" { return true }
            if normalized == prefix
                || normalized == "\(prefix).md"
                || normalized.hasPrefix("\(prefix)/") {
                return true
            }
        }
        return false
    }
}

/// Non-`@Published` scoped signal bus for live property and presence deltas.
///
/// Coalesces rapid mutations within a single main-runloop turn so SwiftUI views
/// only invalidate when a delta intersects their exact path or `ViewLiveDependency`,
/// never triggering global `WorkspaceStore.objectWillChange`.
@MainActor
final class LivePropertySignalBus {
    private let subject = PassthroughSubject<LivePropertyDelta, Never>()
    private var pendingDelta = LivePropertyDelta.empty
    private var flushScheduled = false

    var deltaPublisher: AnyPublisher<LivePropertyDelta, Never> {
        subject.eraseToAnyPublisher()
    }

    func emit(_ delta: LivePropertyDelta) {
        guard !delta.isEmpty else { return }
        pendingDelta.merge(delta)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.flushNow()
        }
    }

    func emit(diff: PathMetadataDiff, presenceInfoChangedPaths: Set<String> = []) {
        let normalizedPresence = Set(presenceInfoChangedPaths.map { $0.lowercased() })
        emit(LivePropertyDelta(
            changedKeysByPath: diff.changedKeysByPath,
            presenceInfoChangedPaths: normalizedPresence
        ))
    }

    func emit(path: String, changedKeys: Set<String>) {
        guard !changedKeys.isEmpty else { return }
        emit(LivePropertyDelta(changedKeysByPath: [path.lowercased(): changedKeys]))
    }

    /// Flushes any pending coalesced delta immediately (useful for deterministic unit tests).
    func flushNow() {
        flushScheduled = false
        guard !pendingDelta.isEmpty else { return }
        let delta = pendingDelta
        pendingDelta = .empty
        subject.send(delta)
    }

    func publisher(forPath storagePath: String, sort: SortSpec? = nil) -> AnyPublisher<Void, Never> {
        let lower = storagePath.lowercased()
        let sortDep = sort.map(ViewLiveDependency.forSort)
        return subject
            .filter { delta in
                delta.affectsPath(lower) || (sortDep.map { delta.intersects($0) } ?? false)
            }
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    func publisher(for dependency: ViewLiveDependency) -> AnyPublisher<Void, Never> {
        guard dependency.hasLiveDependencies else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        return subject
            .filter { $0.intersects(dependency) }
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    func publisherForAnyChange() -> AnyPublisher<Void, Never> {
        subject
            .filter { !$0.isEmpty }
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}

extension WorkspaceStore {
    struct ViewEvaluationKey: Equatable {
        fileprivate let filter: FilterGroup
        fileprivate let sort: SortSpec
        fileprivate let presentation: ViewPresentation
        fileprivate let board: KanbanBoardConfig?
        fileprivate let indexRevision: Int
        fileprivate let liveSignalRevision: UInt64
        fileprivate let visibility: Bool
        fileprivate let roster: WorkspaceMentions.RosterSignature
        fileprivate let memberNames: Set<String>
        fileprivate let unseen: Set<String>
        fileprivate let today: Date
        fileprivate let search: String
    }

    func viewEvaluationKey(
        for view: WorkspaceView,
        extraSearchText: String = "",
        liveSignalRevision: UInt64 = 0
    ) -> ViewEvaluationKey {
        let needsBody = view.filter.dependsOnBodyOrUpdatedAt
            || view.sort.clauses.contains { $0.key == .updatedAt }
            || !extraSearchText.isEmpty
        let indexRevision: Int
        if needsBody {
            indexRevision = revisionTick
        } else if view.viewAs == .todos {
            indexRevision = todosRevisionTick
        } else {
            indexRevision = linkMetadataTick
        }
        let effectiveLiveRevision = ViewLiveDependency.extract(from: view).hasLiveDependencies
            ? liveSignalRevision
            : 0
        return ViewEvaluationKey(
            filter: view.filter,
            sort: view.sort,
            presentation: view.viewAs,
            board: view.viewAs == .kanban ? view.effectiveKanbanConfig : nil,
            indexRevision: indexRevision,
            liveSignalRevision: effectiveLiveRevision,
            visibility: showHiddenPaths,
            roster: WorkspaceMentions.RosterSignature(roster: roster),
            memberNames: currentMemberMatchNames,
            unseen: view.showUnreadIndicator ? unseenPaths : [],
            today: Calendar.current.startOfDay(for: Date()),
            search: extraSearchText
        )
    }

    func evaluateView(
        _ view: WorkspaceView,
        extraSearchText: String = "",
        excludingHostPath: String? = nil,
        now: Date = Date()
    ) -> ViewEvaluationResult {
        let context = ViewEvaluator.Context(
            index: index,
            textForPath: { self.text(for: $0) },
            currentMemberID: roster?.currentMember?.id,
            roster: roster,
            currentMemberNames: currentMemberMatchNames,
            unseenPaths: unseenPaths,
            presenceByPath: presenceByPath,
            propertyRegistry: propertyRegistry,
            now: now,
            includeHidden: showHiddenPaths,
            isScopeHidden: { self.isHidden(scopePath: $0) },
            livePropertiesByPath: liveQueryPropertiesByPath,
            unavailablePropertyKeys: unavailablePropertyKeys,
            excludingHostPath: excludingHostPath
        )
        return ViewEvaluator.evaluate(view: view, extraSearchText: extraSearchText, context: context)
    }

    func markDirtyPinnedViews(for delta: LivePropertyDelta) {
        let currentPinned = allPinnedPathsAcrossLayouts
        guard !currentPinned.isEmpty else { return }
        for path in currentPinned {
            guard isViewNote(path), let resolvedView = resolveView(at: path)?.resolvedView else { continue }
            if delta.intersects(ViewLiveDependency.extract(from: resolvedView)) {
                dirtyPinnedViewLowerPaths.insert(resolvedView.id.lowercased())
            }
        }
    }

    func recomputeDirtyPinnedViewsIfNeeded() -> Bool {
        guard !dirtyPinnedViewLowerPaths.isEmpty else { return false }
        let dirty = dirtyPinnedViewLowerPaths
        dirtyPinnedViewLowerPaths.removeAll()
        let currentPinned = allPinnedPathsAcrossLayouts
        var affectedViews: [(lowerPath: String, view: WorkspaceView)] = []
        for path in currentPinned {
            guard isViewNote(path), let resolvedView = resolveView(at: path)?.resolvedView else { continue }
            let lower = resolvedView.id.lowercased()
            if dirty.contains(lower) {
                affectedViews.append((lower, resolvedView))
            }
        }
        guard !affectedViews.isEmpty else { return false }
        let context = ViewEvaluator.Context(
            index: index,
            textForPath: { self.text(for: $0) },
            currentMemberID: roster?.currentMember?.id,
            roster: roster,
            currentMemberNames: currentMemberMatchNames,
            unseenPaths: unseenPaths,
            presenceByPath: presenceByPath,
            propertyRegistry: propertyRegistry,
            includeHidden: showHiddenPaths,
            isScopeHidden: { self.isHidden(scopePath: $0) },
            livePropertiesByPath: liveQueryPropertiesByPath,
            unavailablePropertyKeys: unavailablePropertyKeys
        )
        var didChange = false
        for (lowerPath, view) in affectedViews {
            let summary = ViewEvaluator.sidebarSummary(for: view, context: context)
            if cachedPinnedViewSummariesDict[lowerPath] != summary {
                cachedPinnedViewSummariesDict[lowerPath] = summary
                didChange = true
            }
        }
        if didChange {
            cachedViewSidebarSummariesKey = nil
            if debouncedPinnedViewSummariesDict != nil {
                debouncedPinnedViewSummariesDict = cachedPinnedViewSummariesDict
                debouncedPinnedViewSummariesPaths = currentPinned
            }
        }
        return didChange
    }

    func refreshPinnedViewSummaries(for delta: LivePropertyDelta) {
        markDirtyPinnedViews(for: delta)
        guard !dirtyPinnedViewLowerPaths.isEmpty else { return }
        if cachedPinnedViewSummariesFastKey == nil {
            _ = pinnedViewSummariesByPath
            pinnedViewSummariesSubject.send(cachedPinnedViewSummariesDict)
            return
        }
        if recomputeDirtyPinnedViewsIfNeeded() {
            pinnedViewSummariesSubject.send(cachedPinnedViewSummariesDict)
        }
    }

    /// Applies persisted `.plugin` property updates directly into `resolvedPropertyRows`,
    /// invalidates `index`, and emits scoped live-property and pinned-view updates without
    /// triggering a full workspace reload or global `objectWillChange`.
    func applyPersistedPluginPropertyDelta(
        storagePaths: Set<String>,
        updatedProperties: [FfiPluginNoteProperty],
        fullRefresh: Bool = false
    ) {
        var nextPluginPropsByPath: [String: [String: PropertyObservation]] = [:]
        for prop in updatedProperties {
            let key = PropertySchema.normalizeKey(prop.key)
            let value = prop.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            nextPluginPropsByPath[prop.storagePath, default: [:]][key] = PropertyObservation(
                raw: value,
                propertyType: prop.propertyType,
                provider: .plugin
            )
        }

        let targetPaths: Set<String>
        if fullRefresh {
            targetPaths = Set(resolvedPropertyRows.keys).union(nextPluginPropsByPath.keys)
        } else {
            targetPaths = storagePaths.union(nextPluginPropsByPath.keys)
        }

        var changedKeysByPath: [String: Set<String>] = [:]
        for storagePath in targetPaths {
            let existing = resolvedPropertyRows[storagePath] ?? [:]
            var updated = existing.filter { $0.value.provider != .plugin }
            if let incoming = nextPluginPropsByPath[storagePath] {
                for (key, observation) in incoming {
                    updated[key] = observation
                }
            }
            var changedKeys = Set<String>()
            for key in Set(existing.keys).union(updated.keys) where existing[key] != updated[key] {
                changedKeys.insert(key)
            }
            if !changedKeys.isEmpty {
                resolvedPropertyRows[storagePath] = updated
                changedKeysByPath[storagePath.lowercased()] = changedKeys
            }
        }

        if !changedKeysByPath.isEmpty {
            bumpRevisionTick(notifyUI: false)
            let liveDelta = LivePropertyDelta(changedKeysByPath: changedKeysByPath)
            markDirtyPinnedViews(for: liveDelta)
            livePropertySignalBus.emit(liveDelta)
            notifyMetadataIndexChanged()
        }
    }

    func recordObservedPluginDataRevision(_ revision: UInt64) {
        if let existing = lastObservedPluginDataRevision {
            lastObservedPluginDataRevision = max(existing, revision)
        } else {
            lastObservedPluginDataRevision = revision
        }
    }

    /// Reconciles persisted `.plugin` property diffs, drained foreign plugin deltas, and
    /// same-peer direct sidecar writes (`pluginDataRevision` advances) during `applyReloadSnapshot`
    /// without disturbing unrelated notes or firing on unchanged reloads.
    func reconcilePluginDataAfterReload(
        previousResolvedPropertyRows: [String: [String: PropertyObservation]],
        incomingPropertyRows: [String: [String: PropertyObservation]],
        previousCatalog: LogicalPathCatalog,
        files: [String: String],
        groupChanged: Bool,
        pluginDelta: FfiPluginSyncDelta?,
        snapshotPluginDataRevision: UInt64
    ) {
        let pluginDataRevisionAdvanced: Bool
        if let previous = lastObservedPluginDataRevision {
            pluginDataRevisionAdvanced = (snapshotPluginDataRevision != previous)
        } else {
            pluginDataRevisionAdvanced = false
        }
        lastObservedPluginDataRevision = snapshotPluginDataRevision

        var changedPluginStoragePaths = Set<String>()
        var changedPluginKeysByLowerPath: [String: Set<String>] = [:]
        for storagePath in Set(previousResolvedPropertyRows.keys).union(incomingPropertyRows.keys) {
            let prevPlugin = (previousResolvedPropertyRows[storagePath] ?? [:]).filter { $0.value.provider == .plugin }
            let nextPlugin = (incomingPropertyRows[storagePath] ?? [:]).filter { $0.value.provider == .plugin }
            guard prevPlugin != nextPlugin else { continue }
            changedPluginStoragePaths.insert(storagePath)
            var keys = Set<String>()
            for key in Set(prevPlugin.keys).union(nextPlugin.keys) where prevPlugin[key] != nextPlugin[key] {
                keys.insert(key)
            }
            if !keys.isEmpty {
                changedPluginKeysByLowerPath[storagePath.lowercased()] = keys
            }
        }

        if !changedPluginKeysByLowerPath.isEmpty {
            let liveDelta = LivePropertyDelta(changedKeysByPath: changedPluginKeysByLowerPath)
            markDirtyPinnedViews(for: liveDelta)
            livePropertySignalBus.emit(liveDelta)
        }

        if groupChanged || pluginDelta?.fullRefresh == true {
            pluginHost.emitWildcardNoteDataChange()
            return
        }

        var affectedLogicalPaths = Set<String>()
        if let pluginDelta {
            for note in pluginDelta.changedNotes {
                affectedLogicalPaths.insert(note.logicalPath)
            }
        }
        for storagePath in changedPluginStoragePaths {
            let logicalPath = files[storagePath] != nil
                ? pathCatalog.logicalPath(forStorage: storagePath)
                : previousCatalog.logicalPath(forStorage: storagePath)
            affectedLogicalPaths.insert(logicalPath)
        }

        if !affectedLogicalPaths.isEmpty {
            for logicalPath in affectedLogicalPaths.sorted() {
                pluginHost.notifyScopedNoteDataMutation(logicalPath: logicalPath, pluginID: nil)
            }
        } else if pluginDataRevisionAdvanced {
            // Same-peer direct sidecar write (e.g. pad/create bypassing SpitiPluginNoteDataBridge):
            // drainPluginDataChanges skips own-origin and no .plugin property changed.
            pluginHost.emitWildcardNoteDataChange()
        }
    }

    /// Applies drained `plugin/<note_uuid>` persisted property changes directly into
    /// `resolvedPropertyRows`, invalidates `index`, and emits scoped live-property and
    /// plugin note-data signals without triggering `reconcileFolderAsync(forceReload: true)`
    /// or `pluginHost.refreshFromStore()`.
    func applyPluginSyncDelta(_ delta: FfiPluginSyncDelta, pluginDataRevision: UInt64? = nil) {
        if let pluginDataRevision {
            recordObservedPluginDataRevision(pluginDataRevision)
        }
        applyPersistedPluginPropertyDelta(
            storagePaths: Set(delta.changedNotes.map(\.storagePath)),
            updatedProperties: delta.updatedProperties,
            fullRefresh: delta.fullRefresh
        )
        if delta.fullRefresh {
            pluginHost.emitWildcardNoteDataChange()
        } else {
            for note in delta.changedNotes {
                pluginHost.notifyScopedNoteDataMutation(logicalPath: note.logicalPath, pluginID: nil)
            }
        }
    }
}
