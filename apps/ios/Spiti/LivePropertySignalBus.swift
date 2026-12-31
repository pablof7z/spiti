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
        ViewEngineBridge.extractViewLiveDependencies(view)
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
        let normalized = CanonicalLogicalPath(withSlash).rawValue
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
        deltaPublisher(for: dependency)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    func deltaPublisher(for dependency: ViewLiveDependency) -> AnyPublisher<LivePropertyDelta, Never> {
        guard dependency.hasLiveDependencies else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        return subject
            .filter { $0.intersects(dependency) }
            .eraseToAnyPublisher()
    }

    func publisherForAnyChange() -> AnyPublisher<Void, Never> {
        subject
            .filter { !$0.isEmpty }
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}
