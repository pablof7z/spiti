import Foundation

/// Authoritative ownership provenance for a parameter in a resolved schema.
public enum ParameterProvenance: Equatable, Hashable, Sendable {
    case base
    case pluginDynamic(parentID: String)

    public var parentID: String? {
        switch self {
        case .base: return nil
        case .pluginDynamic(let id): return id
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

/// Resolved schema combining base parameters and Layer-2 plugin dynamic parameters.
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

/// Pure, `Sendable` helper owning base + Layer-2 plugin dynamic schema merge/pruning
/// and `Disposition` completion/formatting helpers.
public struct ParameterTypeRegistry: Sendable {
    public static let shared = ParameterTypeRegistry()

    public init() {}

    public func resolveSchema(
        base: [CommandParameter],
        pluginDynamic: [DynamicParameterGroup] = []
    ) -> ResolvedParameterSchema {
        var claimedIDs: Set<String> = []
        var resolved: [ResolvedCommandParameter] = []

        for param in base {
            if claimedIDs.insert(param.id).inserted {
                resolved.append(ResolvedCommandParameter(parameter: param, provenance: .base))
            }
        }

        for group in pluginDynamic {
            for param in group.parameters {
                guard claimedIDs.insert(param.id).inserted else {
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

    public func completions(for parameter: CommandParameter, query: String) -> [CommandCompletion]? {
        guard parameter.semanticType == .disposition else { return nil }
        let allowed: [DispositionKind] = (parameter.allowedValues ?? [])
            .compactMap { DispositionKind(wireValue: $0.stringValue) }
        let candidates = allowed.isEmpty ? DispositionKind.wireKinds : allowed
        let defaultKind = Disposition(wireValue: parameter.defaultValue?.stringValue)?.kind
        let supportsExternal = candidates.contains(.externalApp)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var results: [CommandCompletion] = []
        if !needle.isEmpty,
           let parsed = Disposition(wireValue: needle),
           case .split(_, .some) = parsed,
           candidates.contains(parsed.kind) {
            results.append(
                CommandCompletion(
                    id: parsed.wireValue,
                    title: parsed.defaultShortLabel(supportsExternal: supportsExternal),
                    subtitle: parsed.wireValue,
                    systemImage: parsed.defaultSystemImage
                )
            )
        }

        for kind in candidates {
            let title = kind.defaultShortLabel(supportsExternal: supportsExternal)
            if !needle.isEmpty,
               !title.lowercased().contains(needle),
               !kind.wireValue.lowercased().contains(needle) {
                continue
            }
            results.append(
                CommandCompletion(
                    id: kind.wireValue,
                    title: title,
                    subtitle: nil,
                    systemImage: kind.defaultSystemImage,
                    badge: kind == defaultKind ? "Default" : nil
                )
            )
        }
        return results
    }

    public func splitSizeCompletions(query: String) -> [CommandCompletion] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [CommandCompletion] = []
        var seenWire: Set<String> = []

        if !needle.isEmpty, let custom = SplitPaneSize.parse(needle) {
            let wire = custom.wireValue
            seenWire.insert(wire)
            results.append(
                CommandCompletion(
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
                CommandCompletion(
                    id: wire,
                    title: preset.label,
                    subtitle: nil,
                    systemImage: "rectangle.split.2x1"
                )
            )
        }

        return results
    }

    public func displayTitle(
        for semanticType: CommandSemanticType,
        value: CommandValue,
        parameter: CommandParameter? = nil
    ) -> String? {
        guard semanticType == .disposition,
              let disposition = Disposition(wireValue: value.stringValue) else {
            return nil
        }
        let allowed = (parameter?.allowedValues ?? []).compactMap { DispositionKind(wireValue: $0.stringValue) }
        return disposition.defaultShortLabel(supportsExternal: allowed.contains(.externalApp))
    }
}
