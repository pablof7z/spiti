import Foundation

/// Generic capability set declaring which `DispositionKind` values a navigation target supports
/// and which one is its default.
public struct OpenTargetCapabilities: Equatable, Hashable, Sendable {
    public let defaultDisposition: DispositionKind
    public let supported: Set<DispositionKind>

    public init(
        defaultDisposition: DispositionKind,
        supported: Set<DispositionKind>
    ) {
        self.defaultDisposition = defaultDisposition
        self.supported = supported.union([defaultDisposition])
    }

    /// Derives `OpenTargetCapabilities` directly from a command's `.disposition` parameter.
    public init?(from parameters: [CommandParameter]) {
        guard let param = parameters.first(where: { $0.semanticType == .disposition }) else {
            return nil
        }
        let allowedKinds: [DispositionKind] = (param.allowedValues ?? [])
            .compactMap { DispositionKind(wireValue: $0.stringValue) }
        let defaultKind = Disposition(wireValue: param.defaultValue?.stringValue)?.kind
            ?? allowedKinds.first
            ?? .currentPane
        let supportedSet = allowedKinds.isEmpty
            ? Set(DispositionKind.wireKinds)
            : Set(allowedKinds)
        self.init(defaultDisposition: defaultKind, supported: supportedSet)
    }

    public func supports(_ kind: DispositionKind) -> Bool {
        supported.contains(kind)
    }

    public var orderedSupported: [DispositionKind] {
        DispositionKind.pickerOrder.filter { supported.contains($0) }
    }

    public static func allPaneTargets(
        default defaultDisposition: DispositionKind = .currentPane
    ) -> OpenTargetCapabilities {
        OpenTargetCapabilities(
            defaultDisposition: defaultDisposition,
            supported: [
                .currentPane, .newTab, .backgroundTab,
                .splitRight, .splitLeft, .splitDown, .splitUp,
                .newWindow,
            ]
        )
    }

    public static let windowOnly = OpenTargetCapabilities(
        defaultDisposition: .currentPane,
        supported: [.currentPane, .newWindow]
    )

    public static let externalOrInApp = OpenTargetCapabilities(
        defaultDisposition: .externalApp,
        supported: [
            .externalApp, .currentPane, .newTab, .backgroundTab,
            .splitRight, .splitLeft, .splitDown, .splitUp, .newWindow,
        ]
    )
}

public extension DispositionKind {
    /// Single source of truth for short display labels shared by `ParameterTypeRegistry` and UI presentation.
    func defaultShortLabel(supportsExternal: Bool = false) -> String {
        switch self {
        case .currentPane: return supportsExternal ? "In App" : "Current Pane"
        case .newTab: return "New Tab"
        case .backgroundTab: return "Background Tab"
        case .splitRight: return "Split Right"
        case .splitLeft: return "Split Left"
        case .splitDown: return "Split Below"
        case .splitUp: return "Split Above"
        case .newWindow: return "New Window"
        case .externalApp: return "External Browser"
        }
    }

    /// Single source of truth for SF Symbols shared by `ParameterTypeRegistry` and UI presentation.
    var defaultSystemImage: String {
        switch self {
        case .currentPane: return "arrow.right.circle"
        case .newTab: return "plus.rectangle.on.rectangle"
        case .backgroundTab: return "rectangle.stack.badge.plus"
        case .splitRight, .splitLeft: return "rectangle.split.2x1"
        case .splitDown, .splitUp: return "rectangle.split.1x2"
        case .newWindow: return "macwindow.badge.plus"
        case .externalApp: return "safari"
        }
    }
}

public extension Disposition {
    func defaultShortLabel(supportsExternal: Bool = false) -> String {
        let base = kind.defaultShortLabel(supportsExternal: supportsExternal)
        if case .split(_, let size?) = self {
            return "\(base) · \(size.shortLabel)"
        }
        return base
    }

    var defaultSystemImage: String {
        kind.defaultSystemImage
    }
}

public extension CommandParameter {
    /// Convenience factory for declaring an optional `.disposition` parameter from `OpenTargetCapabilities`.
    static func disposition(
        capabilities: OpenTargetCapabilities = .allPaneTargets(),
        placeholder: String = "Target"
    ) -> CommandParameter {
        CommandParameter(
            id: CommandParameterID.disposition,
            placeholder: placeholder,
            kind: .entity,
            semanticType: .disposition,
            isOptional: true,
            defaultValue: .string(capabilities.defaultDisposition.wireValue),
            allowedValues: capabilities.orderedSupported.map { .string($0.wireValue) }
        )
    }
}
