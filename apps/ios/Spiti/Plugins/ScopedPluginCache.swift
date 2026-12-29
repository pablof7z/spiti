import Combine
import Foundation

/// Shared non-`@Published` per-path/wildcard revisioned cache owned by `SpitiPluginHost`
/// for editor presentations (`editorDecorations` and `anchoredBlocks`).
///
/// Explicitly separates silent cache-entry eviction (`clearEntry(for:)` / `clearEntries()`,
/// zero `invalidatedSubject` emission) from reactive UI wakeups (`invalidate(for:allocateRevision:)`).
@MainActor
final class ScopedPluginCache<Value> {
    private struct Entry {
        let cacheRevision: Int
        let documentRevision: Int
        let blockHostRevision: Int
        let storeID: ObjectIdentifier?
        let value: Value
    }

    /// Scoped per-path invalidation stream (`nil` for wildcard invalidation).
    let invalidatedSubject = PassthroughSubject<String?, Never>()

    private var entries: [CanonicalLogicalPath: Entry] = [:]
    private var revisionsByPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardRevision: Int = 0

    func revision(for logicalPath: String) -> Int {
        let canonical = CanonicalLogicalPath(logicalPath)
        return max(revisionsByPath[canonical] ?? 0, wildcardRevision)
    }

    func getOrCompute(
        for logicalPath: String,
        documentRevision: () -> Int = { 0 },
        blockHostRevision: () -> Int,
        storeID: () -> ObjectIdentifier?,
        compute: () -> Value
    ) -> Value {
        let canonical = CanonicalLogicalPath(logicalPath)
        let startCacheRev = revision(for: canonical.rawValue)
        let startDocRev = documentRevision()
        let startBlockRev = blockHostRevision()
        let startStoreID = storeID()
        if let cached = entries[canonical],
           cached.cacheRevision == startCacheRev,
           cached.documentRevision == startDocRev,
           cached.blockHostRevision == startBlockRev,
           cached.storeID == startStoreID {
            return cached.value
        }
        let computed = compute()
        if revision(for: canonical.rawValue) == startCacheRev,
           documentRevision() == startDocRev,
           blockHostRevision() == startBlockRev,
           storeID() == startStoreID {
            entries[canonical] = Entry(
                cacheRevision: startCacheRev,
                documentRevision: startDocRev,
                blockHostRevision: startBlockRev,
                storeID: startStoreID,
                value: computed
            )
        }
        return computed
    }

    /// Evicts a single path's cached entry without bumping revision or emitting a UI wakeup.
    func clearEntry(for canonical: CanonicalLogicalPath) {
        entries.removeValue(forKey: canonical)
    }

    /// Evicts all cached entries without bumping revision or emitting a UI wakeup.
    func clearEntries() {
        entries.removeAll()
    }

    /// Evicts cache, bumps revision, and emits on `invalidatedSubject` (`nil` for wildcard).
    func invalidate(for logicalPath: String?, allocateRevision: () -> Int) {
        if let logicalPath {
            let canonical = CanonicalLogicalPath(logicalPath)
            entries.removeValue(forKey: canonical)
            revisionsByPath[canonical] = allocateRevision()
            invalidatedSubject.send(canonical.rawValue)
        } else {
            entries.removeAll()
            revisionsByPath.removeAll()
            wildcardRevision = allocateRevision()
            invalidatedSubject.send(nil)
        }
    }
}
