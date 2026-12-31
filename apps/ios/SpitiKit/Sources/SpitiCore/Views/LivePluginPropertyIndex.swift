import Foundation
import NotesPeer

/// Incrementally maintained index of live (non-persisted) properties from plugins and presence.
///
/// Keeps a pre-merged per-path dictionary so `ViewEvaluator` reads `mergedPropertiesByPath` in O(1)
/// instead of rebuilding the merged map across all providers on every evaluation.
public struct LivePluginPropertyIndex {
    private var pluginRowsByProvider: [String: [String: [String: PropertyObservation]]] = [:]
    private var presenceRowsByPath: [String: [String: PropertyObservation]] = [:]
    public private(set) var mergedPropertiesByPath: [String: [String: PropertyObservation]] = [:]

    @discardableResult
    public mutating func replacePresence(rows: [String: [String: PropertyObservation]]) -> Bool {
        guard presenceRowsByPath != rows else { return false }
        var touched = Set(presenceRowsByPath.keys)
        touched.formUnion(rows.keys)
        presenceRowsByPath = rows
        recomputeMerged(forPaths: touched)
        return true
    }

    @discardableResult
    public mutating func replacePlugin(
        pluginID: String,
        rows: [String: [String: PropertyObservation]]
    ) -> Bool {
        let previous = pluginRowsByProvider[pluginID] ?? [:]
        guard previous != rows else { return false }
        var touched = Set(previous.keys)
        touched.formUnion(rows.keys)
        pluginRowsByProvider[pluginID] = rows.isEmpty ? nil : rows
        recomputeMerged(forPaths: touched)
        return true
    }

    @discardableResult
    public mutating func patchPlugin(
        pluginID: String,
        upserts: [String: [String: PropertyObservation]],
        removals: Set<String>
    ) -> Bool {
        guard !upserts.isEmpty || !removals.isEmpty else { return false }
        var providerRows = pluginRowsByProvider[pluginID] ?? [:]
        var touched = Set<String>()

        for path in removals where upserts[path] == nil {
            if providerRows.removeValue(forKey: path) != nil {
                touched.insert(path)
            }
        }
        for (path, row) in upserts {
            if row.isEmpty {
                if providerRows.removeValue(forKey: path) != nil {
                    touched.insert(path)
                }
            } else if providerRows[path] != row {
                providerRows[path] = row
                touched.insert(path)
            }
        }
        guard !touched.isEmpty else { return false }
        pluginRowsByProvider[pluginID] = providerRows.isEmpty ? nil : providerRows
        recomputeMerged(forPaths: touched)
        return true
    }

    private mutating func recomputeMerged(forPaths paths: Set<String>) {
        guard !paths.isEmpty else { return }
        let sortedProviders = pluginRowsByProvider.keys.sorted()
        for path in paths {
            var combined: [String: PropertyObservation] = [:]
            for provider in sortedProviders {
                if let values = pluginRowsByProvider[provider]?[path] {
                    combined.merge(values, uniquingKeysWith: { first, _ in first })
                }
            }
            if let presence = presenceRowsByPath[path] {
                combined.merge(presence, uniquingKeysWith: { _, live in live })
            }
            mergedPropertiesByPath[path] = combined.isEmpty ? nil : combined
        }
    }

    public init() {}
}
