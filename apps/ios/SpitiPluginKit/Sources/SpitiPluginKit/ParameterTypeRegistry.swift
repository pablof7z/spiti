import Foundation

/// Authoritative ownership provenance for a parameter in a resolved schema.
public enum ParameterProvenance: Equatable, Hashable, Sendable {
    case base
    case typeDynamic(parentID: String)
    case pluginDynamic(parentID: String)

    public var parentID: String? {
        switch self {
        case .base: return nil
        case .typeDynamic(let id), .pluginDynamic(let id): return id
        }
    }
}

/// One resolved parameter paired with the winning provenance layer that owns its ID.
public struct ResolvedCommandParameter: Identifiable, Equatable, Hashable, Sendable {
    public let parameter: CommandParameter
    public let provenance: ParameterProvenance

    public var id: String { parameter.id }

    public init(parameter: CommandParameter, provenance: ParameterProvenance) {
        self.parameter = parameter
        self.provenance = provenance
    }
}

/// Resolved 2-layer parameter schema preserving winning provenance per parameter ID.
public struct ResolvedParameterSchema: Equatable, Hashable, Sendable {
    public let entries: [ResolvedCommandParameter]
    private let entryByID: [String: ResolvedCommandParameter]

    public var parameters: [CommandParameter] {
        entries.map(\.parameter)
    }

    public func provenance(for id: String) -> ParameterProvenance? {
        entryByID[id]?.provenance
    }

    public func parameter(for id: String) -> CommandParameter? {
        entryByID[id]?.parameter
    }

    public func parameter(id: String) -> CommandParameter? {
        entryByID[id]?.parameter
    }

    public init(entries: [ResolvedCommandParameter]) {
        self.entries = entries
        self.entryByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Pure, store-independent provider for a `CommandSemanticType` (such as `.disposition` or `.splitSize`).
public protocol ParameterTypeProvider: Sendable {
    var semanticType: CommandSemanticType { get }
    func completions(for parameter: CommandParameter, query: String) -> [PluginCommandCompletion]
    func dynamicParameters(for parameter: CommandParameter, boundValue: CommandValue?) -> [CommandParameter]
    func displayTitle(for value: CommandValue, parameter: CommandParameter?) -> String?
}

/// Pure, `Sendable` registry owning type-level completions, Layer-1 dynamic expansion,
/// 2-layer schema resolution with collision precedence, and provenance-driven binding pruning.
public struct ParameterTypeRegistry: Sendable {
    public static let shared = ParameterTypeRegistry(providers: [
        DispositionParameterTypeProvider(),
        SplitSizeParameterTypeProvider(),
    ])

    private let providersByType: [CommandSemanticType: any ParameterTypeProvider]

    public init(providers: [any ParameterTypeProvider]) {
        var map: [CommandSemanticType: any ParameterTypeProvider] = [:]
        for provider in providers {
            map[provider.semanticType] = provider
        }
        self.providersByType = map
    }

    public func provider(for semanticType: CommandSemanticType) -> (any ParameterTypeProvider)? {
        providersByType[semanticType]
    }

    public func completions(for parameter: CommandParameter, query: String) -> [PluginCommandCompletion]? {
        providersByType[parameter.semanticType]?.completions(for: parameter, query: query)
    }

    public func displayTitle(for semanticType: CommandSemanticType, value: CommandValue, parameter: CommandParameter? = nil) -> String? {
        providersByType[semanticType]?.displayTitle(for: value, parameter: parameter)
    }

    /// Resolves base parameters, Layer-1 type-generated dynamic parameters (inserted immediately after their parent),
    /// and Layer-2 plugin-generated dynamic parameters (appended), deduplicating by `id` with strict precedence
    /// (`.base` > `.typeDynamic` > `.pluginDynamic`) so colliding losers never acquire ownership of an existing ID.
    public func resolveSchema(
        base: [CommandParameter],
        boundArguments: [String: CommandValue],
        pluginDynamic: [DynamicParameterGroup] = []
    ) -> ResolvedParameterSchema {
        var claimedIDs: Set<String> = []
        var baseClaimedIDs: Set<String> = Set(base.map(\.id))
        var resolved: [ResolvedCommandParameter] = []

        // Pass 1: base parameters + Layer-1 type-dynamic children immediately after each base parent.
        for param in base {
            if claimedIDs.insert(param.id).inserted {
                resolved.append(ResolvedCommandParameter(parameter: param, provenance: .base))
            }
            if let provider = providersByType[param.semanticType] {
                let effectiveValue = boundArguments[param.id] ?? param.defaultValue
                for child in provider.dynamicParameters(for: param, boundValue: effectiveValue) {
                    guard !baseClaimedIDs.contains(child.id), claimedIDs.insert(child.id).inserted else {
                        continue
                    }
                    resolved.append(
                        ResolvedCommandParameter(parameter: child, provenance: .typeDynamic(parentID: param.id))
                    )
                }
            }
        }

        // Pass 2: Layer-2 plugin-dynamic parameters (cannot overwrite base or Layer-1 IDs).
        for group in pluginDynamic {
            for param in group.parameters {
                guard !baseClaimedIDs.contains(param.id), claimedIDs.insert(param.id).inserted else {
                    continue
                }
                resolved.append(
                    ResolvedCommandParameter(
                        parameter: param,
                        provenance: .pluginDynamic(parentID: group.parentParameterID)
                    )
                )
            }
        }

        return ResolvedParameterSchema(entries: resolved)
    }

    /// Computes which parameter IDs should be pruned when `parameterID` is mutated, strictly from effective
    /// ownership in `previousSchema` vs `nextSchema`. A colliding loser never owns that ID, so mutating it
    /// cannot prune a higher-precedence binding.
    public func prunedParameterIDs(
        afterMutating parameterID: String,
        previousSchema: ResolvedParameterSchema,
        nextSchema: ResolvedParameterSchema
    ) -> Set<String> {
        var pruned: Set<String> = []
        for entry in previousSchema.entries {
            guard entry.provenance.parentID == parameterID else { continue }
            let nextProvenance = nextSchema.provenance(for: entry.id)
            if nextProvenance != entry.provenance {
                pruned.insert(entry.id)
            }
        }
        return pruned
    }

    /// Pure, binding-agnostic mutator applying a binding update and pruning only bindings whose effective
    /// provenance belonged to `parameterID` and disappeared in `nextSchema`.
    public func mutateBinding<Value>(
        bindings: [String: Value],
        set value: Value?,
        for parameterID: String,
        previousSchema: ResolvedParameterSchema,
        nextSchema: ResolvedParameterSchema
    ) -> [String: Value] {
        var updated = bindings
        if let value {
            updated[parameterID] = value
        } else {
            updated.removeValue(forKey: parameterID)
        }
        for id in prunedParameterIDs(
            afterMutating: parameterID,
            previousSchema: previousSchema,
            nextSchema: nextSchema
        ) {
            updated.removeValue(forKey: id)
        }
        return updated
    }
}

private struct DispositionParameterTypeProvider: ParameterTypeProvider {
    let semanticType: CommandSemanticType = .disposition

    func completions(for parameter: CommandParameter, query: String) -> [PluginCommandCompletion] {
        let allowed: [OpenDisposition] = (parameter.allowedValues ?? [])
            .compactMap { OpenDisposition(wireValue: $0.stringValue) }
        let candidates = allowed.isEmpty ? OpenDisposition.wireDispositions : allowed
        let defaultDisposition = OpenDisposition(wireValue: parameter.defaultValue?.stringValue)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return candidates.compactMap { disposition in
            let title = disposition.defaultShortLabel(supportsExternal: candidates.contains(.externalApp))
            if !needle.isEmpty,
               !title.lowercased().contains(needle),
               !disposition.wireValue.lowercased().contains(needle) {
                return nil
            }
            return PluginCommandCompletion(
                id: disposition.wireValue,
                title: title,
                subtitle: nil,
                systemImage: disposition.defaultSystemImage,
                badge: disposition == defaultDisposition ? "Default" : nil
            )
        }
    }

    func dynamicParameters(for parameter: CommandParameter, boundValue: CommandValue?) -> [CommandParameter] {
        guard let disposition = OpenDisposition(wireValue: boundValue?.stringValue),
              disposition.isSplit else {
            return []
        }
        let placeholder = disposition.isVerticalSplit ? "Width" : "Height"
        return [
            CommandParameter(
                id: CommandParameterID.splitSize,
                placeholder: placeholder,
                kind: .entity,
                semanticType: .splitSize,
                isOptional: true
            ),
        ]
    }

    func displayTitle(for value: CommandValue, parameter: CommandParameter?) -> String? {
        guard let disposition = OpenDisposition(wireValue: value.stringValue) else {
            return nil
        }
        let allowed = (parameter?.allowedValues ?? []).compactMap { OpenDisposition(wireValue: $0.stringValue) }
        return disposition.defaultShortLabel(supportsExternal: allowed.contains(.externalApp))
    }
}

private struct SplitSizeParameterTypeProvider: ParameterTypeProvider {
    let semanticType: CommandSemanticType = .splitSize

    func completions(for parameter: CommandParameter, query: String) -> [PluginCommandCompletion] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [PluginCommandCompletion] = []
        var seenWire: Set<String> = []

        if !needle.isEmpty, let custom = SplitPaneSize.parse(needle) {
            let wire = custom.wireValue
            seenWire.insert(wire)
            results.append(
                PluginCommandCompletion(
                    id: wire,
                    title: "Custom (\(custom.shortLabel))",
                    subtitle: "Use \(wire)",
                    systemImage: "slider.horizontal.3"
                )
            )
        }

        for preset in SplitPaneSize.presets {
            let wire = preset.size.wireValue
            guard !seenWire.contains(wire) else { continue }
            if !needle.isEmpty,
               !preset.label.lowercased().contains(needle),
               !wire.lowercased().contains(needle) {
                continue
            }
            seenWire.insert(wire)
            results.append(
                PluginCommandCompletion(
                    id: wire,
                    title: preset.label,
                    subtitle: nil,
                    systemImage: "rectangle.split.2x1"
                )
            )
        }

        return results
    }

    func dynamicParameters(for parameter: CommandParameter, boundValue: CommandValue?) -> [CommandParameter] {
        []
    }

    func displayTitle(for value: CommandValue, parameter: CommandParameter?) -> String? {
        SplitPaneSize.parse(value.stringValue)?.shortLabel
    }
}
