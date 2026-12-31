import Foundation

/// App-only persistence for the Todos screen's preferred `SortSpec`.
public enum TodoSortStore {
    public static let storageKey = "todos-sort-order"

    @MainActor
    public static func load(from defaults: UserDefaults? = nil) -> SortSpec {
        let resolved = defaults ?? SpitiAppPreferences.resolve()
        return decode(resolved.string(forKey: storageKey))
    }

    @MainActor
    public static func save(_ spec: SortSpec, to defaults: UserDefaults? = nil) {
        let resolved = defaults ?? SpitiAppPreferences.resolve()
        resolved.set(encode(spec), forKey: storageKey)
    }

    /// Decodes a persisted Todo sort preference string (preset token or JSON `SortSpec`).
    public static func decode(_ raw: String?) -> SortSpec {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .todoMostRecent
        }
        switch raw {
        case "mostRecent": return .todoMostRecent
        case "oldestFirst": return .todoOldestFirst
        case "pageName": return .todoPageName
        case "mostTodos": return .todoMostTodos
        default:
            if let data = raw.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(SortSpec.self, from: data) {
                return decoded
            }
            if let single = SortSpec(rawValue: raw) {
                return single
            }
            return .todoMostRecent
        }
    }

    public static func encode(_ spec: SortSpec) -> String {
        if spec.clauses.count == 1 && spec.limit == nil {
            return spec.primary.wireToken
        }
        if let data = try? JSONEncoder().encode(spec),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return spec.primary.wireToken
    }
}
