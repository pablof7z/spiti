import Foundation

public struct PluginNoteMetadataField: Hashable, Codable, Sendable {
    public let key: String
    public let label: String
    public let value: String

    public init(key: String, label: String, value: String) {
        self.key = key
        self.label = label
        self.value = value
    }
}

/// Incremental or full update pushed by a plugin to its own computed-metadata slice.
public enum PluginMetadataUpdate: Equatable, Sendable {
    case replace([String: [PluginNoteMetadataField]])
    case patch(upserts: [String: [PluginNoteMetadataField]], removals: Set<String>)
}

/// Host-scoped write sink bound to one plugin ID so a plugin can only update its own metadata slice.
public struct PluginMetadataSink: @unchecked Sendable {
    private let updateHandler: @MainActor (PluginMetadataUpdate) -> Void

    public init(updateHandler: @escaping @MainActor (PluginMetadataUpdate) -> Void) {
        self.updateHandler = updateHandler
    }

    @MainActor
    public func apply(_ update: PluginMetadataUpdate) {
        updateHandler(update)
    }

    @MainActor
    public func patchMetadata(
        upserts: [String: [PluginNoteMetadataField]] = [:],
        removals: Set<String> = []
    ) {
        guard !upserts.isEmpty || !removals.isEmpty else { return }
        updateHandler(.patch(upserts: upserts, removals: removals))
    }

    @MainActor
    public func replaceMetadata(byLogicalPath: [String: [PluginNoteMetadataField]]) {
        updateHandler(.replace(byLogicalPath))
    }
}

/// Lifecycle and incremental binding events delivered to a `PluginComputedPropertyProviding` plugin.
public enum PluginComputedMetadataEvent: Equatable, Sendable {
    case activated(bindingsByKey: [String: [String: String]])
    case bindingsChanged(propertyKey: String, upserts: [String: String], removals: Set<String>)
    case localConfigChanged
    case deactivated
}

/// Opt-in capability for declaring read-only plugin-computed note properties and
/// pushing live values through `PluginMetadataSink`.
@MainActor
public protocol PluginComputedPropertyProviding: SpitiUIPlugin {
    var computedPropertyDescriptors: [PluginComputedPropertyDescriptor] { get }
    var observedBindingPropertyKeys: Set<String> { get }

    func onComputedMetadataEvent(
        _ event: PluginComputedMetadataEvent,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    )
}

public extension PluginComputedPropertyProviding {
    var observedBindingPropertyKeys: Set<String> { [] }
}
