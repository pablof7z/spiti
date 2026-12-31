import Combine
import Foundation
import SwiftUI

public struct AppSettingsEntry: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let badgeTint: Color?
    public let content: AnyView

    public init(id: String, title: String, systemImage: String, badgeTint: Color? = nil, content: AnyView) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.badgeTint = badgeTint
        self.content = content
    }
}

public struct PathOverflowAction: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let isSelected: Bool
    public let role: ButtonRole?
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        systemImage: String,
        isSelected: Bool = false,
        role: ButtonRole? = nil,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.role = role
        self.perform = perform
    }
}

public struct PathSettingsSection: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String?
    public let badgeText: String?
    public let content: AnyView

    public init(
        id: String,
        title: String,
        systemImage: String? = nil,
        badgeText: String? = nil,
        content: AnyView
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.badgeText = badgeText
        self.content = content
    }
}

public struct SidebarAccessoryAction: Identifiable {
    public let id: String
    public let systemImage: String
    public let accessibilityLabel: String
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        systemImage: String,
        accessibilityLabel: String,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.perform = perform
    }
}

public struct SidebarAccessory: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let icon: ExtensionIcon
    public let progress: Double?
    public let primaryDescriptor: PaneDescriptor?
    public let primaryCapabilities: OpenTargetCapabilities
    public let actions: [SidebarAccessoryAction]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: ExtensionIcon,
        progress: Double? = nil,
        primaryDescriptor: PaneDescriptor? = nil,
        primaryCapabilities: OpenTargetCapabilities = .allPaneTargets(default: .newTab),
        actions: [SidebarAccessoryAction] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.progress = progress
        self.primaryDescriptor = primaryDescriptor
        self.primaryCapabilities = primaryCapabilities
        self.actions = actions
    }
}

public struct ScopedSidebarAccessory: Identifiable {
    public let id: ScopedID
    public let moduleID: String
    public let accessory: SidebarAccessory

    public init(id: ScopedID, moduleID: String, accessory: SidebarAccessory) {
        self.id = id
        self.moduleID = moduleID
        self.accessory = accessory
    }
}

@MainActor
public struct SidebarAccessorySink {
    private let replace: @MainActor ([SidebarAccessory]) -> Void

    public init(replace: @escaping @MainActor ([SidebarAccessory]) -> Void) {
        self.replace = replace
    }

    public func replaceAccessories(_ accessories: [SidebarAccessory]) {
        replace(accessories)
    }
}

public struct ComputedPropertyDescriptor: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Codable, Sendable {
        case boolean
        case string
        case number
    }

    public var id: String { key }
    public let key: String
    public let label: String
    public let kind: Kind

    public init(key: String, label: String, kind: Kind) {
        self.key = key
        self.label = label
        self.kind = kind
    }
}

public enum ComputedMetadataEvent: Equatable, Sendable {
    case activated(bindingsByKey: [String: [String: String]])
    case bindingsChanged(propertyKey: String, upserts: [String: String], removals: Set<String>)
    case localConfigChanged
    case deactivated
}

public enum MetadataSinkUpdate: Equatable, Sendable {
    case replace([String: [NoteMetadataField]])
    case patch(upserts: [String: [NoteMetadataField]], removals: Set<String>)
}

@MainActor
public struct MetadataSink {
    private let emit: @MainActor (MetadataSinkUpdate) -> Void

    public init(emit: @escaping @MainActor (MetadataSinkUpdate) -> Void) {
        self.emit = emit
    }

    public func replaceMetadata(byLogicalPath: [String: [NoteMetadataField]]) {
        emit(.replace(byLogicalPath))
    }

    public func patchMetadata(upserts: [String: [NoteMetadataField]], removals: Set<String>) {
        emit(.patch(upserts: upserts, removals: removals))
    }
}

/// Registry for app settings, sidebar accessories, path overflow actions, path settings sections,
/// and computed note properties.
@MainActor
public final class ChromeRegistry {
    private struct SidebarAccessoryRegistration {
        let moduleID: String
        let onLifecycleChanged: @MainActor (_ active: Bool, _ sink: SidebarAccessorySink) -> Void
    }

    private struct ComputedPropertyRegistration {
        let moduleID: String
        let descriptors: [ComputedPropertyDescriptor]
        let observedKeys: Set<String>
        let onEvent: @MainActor (ComputedMetadataEvent, MetadataSink) -> Void
    }

    /// Non-`@Published` publisher observed strictly by isolated leaf views.
    public let sidebarAccessoriesSubject = CurrentValueSubject<[ScopedSidebarAccessory], Never>([])

    private var appSettingsBuilders: [@MainActor () -> AppSettingsEntry?] = []
    private var pathOverflowBuilders: [@MainActor (ResourceKind, String) -> [PathOverflowAction]] = []
    private var pathSettingsBuilders: [@MainActor (ResourceKind, String) -> [PathSettingsSection]] = []
    private var sidebarRegistrations: [SidebarAccessoryRegistration] = []
    private var sidebarAccessoriesByModule: [String: [ScopedSidebarAccessory]] = [:]
    private var activeSidebarModuleIDs: Set<String> = []
    private var sidebarObserverCount: Int = 0
    private var computedPropertyRegistrations: [ComputedPropertyRegistration] = []

    public init() {}

    public func registerAppSettings(_ build: @escaping @MainActor () -> AppSettingsEntry?) {
        appSettingsBuilders.append(build)
    }

    public func appSettingsEntries() -> [AppSettingsEntry] {
        appSettingsBuilders.compactMap { $0() }
    }

    public func registerPathOverflow(_ build: @escaping @MainActor (ResourceKind, String) -> [PathOverflowAction]) {
        pathOverflowBuilders.append(build)
    }

    public func pathOverflowActions(for resourceKind: ResourceKind, logicalPath: String) -> [PathOverflowAction] {
        pathOverflowBuilders.flatMap { $0(resourceKind, logicalPath) }
    }

    public func registerPathSettings(_ build: @escaping @MainActor (ResourceKind, String) -> [PathSettingsSection]) {
        pathSettingsBuilders.append(build)
    }

    public func pathSettingsSections(for resourceKind: ResourceKind, logicalPath: String) -> [PathSettingsSection] {
        pathSettingsBuilders.flatMap { $0(resourceKind, logicalPath) }
    }

    public func registerSidebarAccessory(
        moduleID: String,
        onLifecycleChanged: @escaping @MainActor (_ active: Bool, _ sink: SidebarAccessorySink) -> Void
    ) {
        sidebarRegistrations.append(SidebarAccessoryRegistration(
            moduleID: moduleID,
            onLifecycleChanged: onLifecycleChanged
        ))
        if sidebarObserverCount > 0 {
            syncSidebarLifecycle(active: true)
        }
    }

    public func acquireSidebarAccessoryObserver() {
        sidebarObserverCount += 1
        if sidebarObserverCount == 1 {
            syncSidebarLifecycle(active: true)
        }
    }

    public func releaseSidebarAccessoryObserver() {
        sidebarObserverCount = max(0, sidebarObserverCount - 1)
        if sidebarObserverCount == 0 {
            syncSidebarLifecycle(active: false)
        }
    }

    public func deactivateSidebarAccessories() {
        sidebarObserverCount = 0
        syncSidebarLifecycle(active: false)
    }

    private func syncSidebarLifecycle(active: Bool) {
        for registration in sidebarRegistrations {
            let moduleID = registration.moduleID
            let wasActive = activeSidebarModuleIDs.contains(moduleID)
            let sink = makeSidebarSink(for: moduleID)
            if active, !wasActive {
                activeSidebarModuleIDs.insert(moduleID)
                registration.onLifecycleChanged(true, sink)
            } else if !active, wasActive {
                activeSidebarModuleIDs.remove(moduleID)
                registration.onLifecycleChanged(false, sink)
                sidebarAccessoriesByModule.removeValue(forKey: moduleID)
            }
        }
        if !active, !sidebarAccessoriesSubject.value.isEmpty {
            sidebarAccessoriesSubject.send([])
        }
    }

    private func makeSidebarSink(for moduleID: String) -> SidebarAccessorySink {
        SidebarAccessorySink { [weak self] items in
            guard let self else { return }
            let scoped = items.map { item in
                ScopedSidebarAccessory(
                    id: ScopedID(moduleID: moduleID, id: item.id),
                    moduleID: moduleID,
                    accessory: item
                )
            }
            if scoped.isEmpty {
                self.sidebarAccessoriesByModule.removeValue(forKey: moduleID)
            } else {
                self.sidebarAccessoriesByModule[moduleID] = scoped
            }
            var merged: [ScopedSidebarAccessory] = []
            for registration in self.sidebarRegistrations {
                if let slice = self.sidebarAccessoriesByModule[registration.moduleID] {
                    merged.append(contentsOf: slice)
                }
            }
            self.sidebarAccessoriesSubject.send(merged)
        }
    }

    public func registerComputedProperties(
        moduleID: String,
        descriptors: [ComputedPropertyDescriptor],
        observedKeys: Set<String>,
        onEvent: @escaping @MainActor (ComputedMetadataEvent, MetadataSink) -> Void
    ) {
        computedPropertyRegistrations.append(ComputedPropertyRegistration(
            moduleID: moduleID,
            descriptors: descriptors,
            observedKeys: observedKeys,
            onEvent: onEvent
        ))
    }

    public struct ComputedPropertyProvider {
        public let moduleID: String
        public let descriptors: [ComputedPropertyDescriptor]
        public let observedKeys: Set<String>
        public let onEvent: @MainActor (ComputedMetadataEvent, MetadataSink) -> Void
    }

    public var computedPropertyDescriptors: [ComputedPropertyDescriptor] {
        computedPropertyRegistrations.flatMap(\.descriptors)
    }

    public var computedPropertyProviders: [ComputedPropertyProvider] {
        computedPropertyRegistrations.map {
            ComputedPropertyProvider(
                moduleID: $0.moduleID,
                descriptors: $0.descriptors,
                observedKeys: $0.observedKeys,
                onEvent: $0.onEvent
            )
        }
    }

    public func dispatchComputedMetadataEvent(_ event: ComputedMetadataEvent, sink: MetadataSink) {
        for registration in computedPropertyRegistrations {
            registration.onEvent(event, sink)
        }
    }
}

/// Direct hook for virtual mount resource views and mount editors.
@MainActor
public final class VirtualMountRegistry {
    public typealias MountEditorFactory = @MainActor (
        _ binding: MountBinding?,
        _ suggestedMountPath: String?,
        _ onSave: @escaping @MainActor (MountBinding) throws -> Void,
        _ onCancel: @escaping @MainActor () -> Void
    ) -> AnyView

    private var resourceViewsByKind: [String: @MainActor (_ logicalPath: String) -> AnyView] = [:]
    private var mountEditorsByModule: [String: MountEditorFactory] = [:]

    public init() {}

    public func register(
        moduleID: String,
        resourceKinds: [String: @MainActor (_ logicalPath: String) -> AnyView],
        makeMountEditor: MountEditorFactory? = nil
    ) {
        for (kind, builder) in resourceKinds {
            resourceViewsByKind[kind] = builder
        }
        if let makeMountEditor {
            mountEditorsByModule[moduleID] = makeMountEditor
        }
    }

    public func makeResourceView(for resourceKind: String, logicalPath: String) -> AnyView? {
        resourceViewsByKind[resourceKind]?(logicalPath)
    }

    public func makeMountEditor(
        for moduleID: String,
        binding: MountBinding?,
        suggestedMountPath: String?,
        onSave: @escaping @MainActor (MountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        mountEditorsByModule[moduleID]?(binding, suggestedMountPath, onSave, onCancel)
    }
}
