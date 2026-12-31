import Combine
import Foundation
import SpitiExtensionPoints
import SpitiPluginKit
import SwiftUI

/// Adapter bridging `SpitiPluginHost` <-> `SpitiExtensionPoints.ExtensionHost`
/// while Pad and Mosaico remain on `SpitiPluginKit`.
@MainActor
final class ExtensionWorkspaceServiceBridge: SpitiExtensionPoints.WorkspaceService {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var activeGroupID: String? { host?.activeGroupID }
    var selectedLogicalPath: String? { host?.selectedLogicalPath }
    var groupMembers: [SpitiExtensionPoints.GroupMember] {
        (host?.groupMembers ?? []).map {
            SpitiExtensionPoints.GroupMember(
                id: $0.id,
                name: $0.name,
                detail: $0.detail,
                active: $0.active,
                hidden: $0.hidden
            )
        }
    }

    func pathExists(_ logicalPath: String) -> Bool {
        host?.workspace.pathExists(logicalPath) ?? false
    }

    func workspaceURI(forLogicalPath logicalPath: String) -> String? {
        host?.workspace.workspaceURI(forLogicalPath: logicalPath)
    }

    func noteSummary(for logicalPath: String) -> SpitiExtensionPoints.NoteSummary? {
        guard let summary = host?.workspace.noteSummary(for: logicalPath) else { return nil }
        return SpitiExtensionPoints.NoteSummary(
            logicalPath: summary.logicalPath,
            title: summary.title,
            properties: summary.properties
        )
    }

    func noteBody(for logicalPath: String) -> String? {
        host?.workspace.noteBody(for: logicalPath)
    }

    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] {
        host?.workspace.noteBindings(propertyKey: propertyKey) ?? []
    }

    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> SpitiExtensionPoints.NoteSummary? {
        guard let summary = host?.workspace.resolveNote(target: target, relativeTo: sourceLogicalPath) else { return nil }
        return SpitiExtensionPoints.NoteSummary(
            logicalPath: summary.logicalPath,
            title: summary.title,
            properties: summary.properties
        )
    }

    func noteIcon(for logicalPath: String) -> SpitiExtensionPoints.ExtensionIcon? {
        nil
    }

    func searchNotes(query: String, limit: Int) -> [SpitiExtensionPoints.NoteSummary] {
        (host?.workspace.searchNotes(query: query, limit: limit) ?? []).map {
            SpitiExtensionPoints.NoteSummary(
                logicalPath: $0.logicalPath,
                title: $0.title,
                properties: $0.properties
            )
        }
    }

    func setNoteProperty(for logicalPath: String, key: String, value: String) throws {
        try host?.workspace.setNoteProperty(for: logicalPath, key: key, value: value)
    }

    func removeNoteProperty(for logicalPath: String, key: String) throws {
        try host?.workspace.removeNoteProperty(for: logicalPath, key: key)
    }

    @discardableResult
    func createNote(at logicalPath: String, content: String) throws -> String {
        try host?.workspace.createNote(at: logicalPath, content: content) ?? logicalPath
    }

    func canArchive(_ logicalPath: String) -> Bool {
        host?.workspace.canArchive(logicalPath) ?? false
    }

    func setArchived(_ archived: Bool, for logicalPath: String) throws {
        try host?.workspace.setArchived(archived, for: logicalPath)
    }

    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> SpitiExtensionPoints.GroupMember {
        guard let host else {
            return SpitiExtensionPoints.GroupMember(id: stableKey, name: name, detail: detail)
        }
        let member = try host.upsertGroupMember(stableKey: stableKey, name: name, detail: detail)
        return SpitiExtensionPoints.GroupMember(
            id: member.id,
            name: member.name,
            detail: member.detail,
            active: member.active,
            hidden: member.hidden
        )
    }

    func removeGroupMember(id: String) throws {
        try host?.removeGroupMember(id: id)
    }

    func readGroupModuleSettings<T: Decodable>(_ type: T.Type, moduleID: String) -> T? {
        guard let notes = host?.hostStore?.notes else { return nil }
        return ModuleSettingsBridge.read(type, moduleID: moduleID, from: notes)
    }

    func mutateGroupModuleSettings<T: Codable>(
        _ type: T.Type,
        moduleID: String,
        defaultValue: @autoclosure () -> T,
        mutate: (inout T) -> Void
    ) throws {
        guard let notes = host?.hostStore?.notes else {
            var value = defaultValue()
            mutate(&value)
            return
        }
        try ModuleSettingsBridge.mutate(
            type,
            moduleID: moduleID,
            defaultValue: defaultValue,
            mutate: mutate,
            in: notes
        )
    }

    func mountPoints(for moduleID: String) -> [SpitiExtensionPoints.MountPoint] {
        (host?.mountPoints(for: moduleID) ?? []).map {
            SpitiExtensionPoints.MountPoint(
                id: $0.mountID,
                moduleID: $0.pluginID,
                logicalPath: $0.logicalPath,
                parentLogicalPath: $0.parentLogicalPath,
                available: $0.available
            )
        }
    }

    func mountBindings(for moduleID: String) -> [SpitiExtensionPoints.MountBinding] {
        (host?.mountBindings(for: moduleID) ?? []).map(ExtensionHostConversions.toExtensionMountBinding)
    }

    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> SpitiExtensionPoints.VirtualPage {
        guard let host else { return SpitiExtensionPoints.VirtualPage() }
        let page = try await host.listVirtualChildren(at: logicalPath, cursor: cursor, limit: limit)
        return SpitiExtensionPoints.VirtualPage(
            nodes: page.nodes.map {
                SpitiExtensionPoints.VirtualNode(
                    logicalPath: $0.logicalPath,
                    title: $0.title,
                    resourceKind: $0.resourceKind,
                    isContainer: $0.isContainer,
                    icon: $0.icon,
                    badgeText: $0.badgeText,
                    statusTone: $0.statusTone.map(ExtensionHostConversions.toExtensionStatusTone)
                )
            },
            nextCursor: page.nextCursor
        )
    }

    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        guard let host else { return path }
        return try host.canonicalMountPath(path, relativeTo: relativeTo)
    }

    func saveMountBinding(_ binding: SpitiExtensionPoints.MountBinding, expectedGroupID: String) async throws -> SpitiExtensionPoints.MountBinding {
        guard let host else { return binding }
        let saved = try await host.saveMountOptionsRaw(
            expectedGroupID: expectedGroupID,
            pluginID: binding.moduleID,
            original: nil,
            path: binding.mountPath,
            encode: { binding.optionsJSON }
        )
        return ExtensionHostConversions.toExtensionMountBinding(saved)
    }

    func removeMount(id: String) throws {
        try host?.removeMount(id: id)
    }

    func invalidateVirtualMounts(for moduleID: String) {
        host?.bumpBlockHostRevision()
    }
}

/// Conversions between `SpitiExtensionPoints` and `SpitiPluginKit` types.
enum ExtensionHostConversions {
    @MainActor
    static func toExtensionPaneDescriptor(
        _ descriptor: PluginPaneDescriptor,
        panes: PaneRegistry
    ) -> PaneDescriptor? {
        if panes.canHandle(kind: descriptor.paneKind) {
            return PaneDescriptor(
                kind: descriptor.paneKind,
                title: descriptor.title,
                systemImage: descriptor.systemImage,
                payloadJSON: descriptor.encodedPayloadJSON
            )
        }
        let qualified = "\(descriptor.pluginID).\(descriptor.paneKind)"
        if panes.canHandle(kind: qualified) {
            return PaneDescriptor(
                kind: qualified,
                title: descriptor.title,
                systemImage: descriptor.systemImage,
                payloadJSON: descriptor.encodedPayloadJSON
            )
        }
        return nil
    }

    static func toPluginPaneDescriptor(_ descriptor: PaneDescriptor) -> PluginPaneDescriptor {
        let pluginID: String
        let paneKind: String
        if let dot = descriptor.kind.firstIndex(of: ".") {
            pluginID = String(descriptor.kind[..<dot])
            paneKind = String(descriptor.kind[descriptor.kind.index(after: dot)...])
        } else {
            pluginID = descriptor.kind
            paneKind = descriptor.kind
        }
        return PluginPaneDescriptor(
            pluginID: pluginID,
            paneKind: paneKind,
            encodedPayloadJSON: descriptor.payloadJSON,
            title: descriptor.title,
            systemImage: descriptor.systemImage
        )
    }

    static func toPluginIcon(_ icon: ExtensionIcon) -> PluginIcon {
        switch icon {
        case .systemSymbol(let name):
            return .systemSymbol(name)
        #if canImport(UIKit)
        case .image(let cacheKey, let image):
            return .image(cacheKey: cacheKey, image: image)
        #endif
        }
    }

    static func toPluginDisposition(_ disposition: SpitiExtensionPoints.Disposition?) -> SpitiPluginKit.Disposition? {
        guard let disposition else { return nil }
        return SpitiPluginKit.Disposition(wireValue: disposition.wireValue)
    }

    static func toPluginCapabilities(_ capabilities: SpitiExtensionPoints.OpenTargetCapabilities) -> SpitiPluginKit.OpenTargetCapabilities {
        let defaultKind = SpitiPluginKit.DispositionKind(wireValue: capabilities.defaultDisposition.wireValue) ?? .currentPane
        let supported = Set(capabilities.supported.compactMap { SpitiPluginKit.DispositionKind(wireValue: $0.wireValue) })
        return SpitiPluginKit.OpenTargetCapabilities(defaultDisposition: defaultKind, supported: supported)
    }

    static func toPluginURLResolution(_ resolution: URLResolution) -> PluginURLResolution {
        switch resolution {
        case .unhandled: return .unhandled
        case .system: return .system
        case .invalid: return .invalid
        case .pane(let descriptor, let actionTitle, let capabilities):
            return .pane(PluginURLPane(
                descriptor: toPluginPaneDescriptor(descriptor),
                actionTitle: actionTitle,
                capabilities: toPluginCapabilities(capabilities)
            ))
        }
    }

    static func toPluginLinkPresentation(_ presentation: LinkPresentation) -> PluginLinkPresentation {
        PluginLinkPresentation(
            title: presentation.title,
            subtitle: presentation.subtitle,
            icon: presentation.icon.map(toPluginIcon)
        )
    }

    static func toPluginAppSettingsEntry(_ entry: AppSettingsEntry) -> PluginAppSettingsEntry {
        PluginAppSettingsEntry(
            id: entry.id,
            title: entry.title,
            systemImage: entry.systemImage,
            content: entry.content
        )
    }

    static func toPluginSidebarAccessory(_ scoped: ScopedSidebarAccessory) -> HostSidebarAccessory {
        let item = scoped.accessory
        let primaryTarget = item.primaryDescriptor.map { descriptor in
            PluginNavigationTarget(
                descriptor: toPluginPaneDescriptor(descriptor),
                capabilities: toPluginCapabilities(item.primaryCapabilities)
            )
        }
        let actions = item.actions.map { action in
            PluginSidebarAccessoryAction(
                id: action.id,
                systemImage: action.systemImage,
                accessibilityLabel: action.accessibilityLabel,
                perform: action.perform
            )
        }
        return HostSidebarAccessory(
            id: PluginScopedID(pluginID: scoped.moduleID, id: item.id),
            pluginID: scoped.moduleID,
            accessory: PluginSidebarAccessory(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                icon: toPluginIcon(item.icon),
                progress: item.progress,
                primaryTarget: primaryTarget,
                actions: actions
            )
        )
    }

    static func toExtensionCommandValue(_ value: SpitiPluginKit.CommandValue) -> SpitiExtensionPoints.CommandValue {
        switch value {
        case .string(let v): return .string(v)
        case .int(let v): return .int(v)
        case .unsignedInt(let v): return .unsignedInt(v)
        case .double(let v): return .double(v)
        case .bool(let v): return .bool(v)
        case .array(let items): return .array(items.map(toExtensionCommandValue))
        case .object(let map): return .object(map.mapValues(toExtensionCommandValue))
        case .null: return .null
        }
    }

    static func toPluginCommandValue(_ value: SpitiExtensionPoints.CommandValue) -> SpitiPluginKit.CommandValue {
        switch value {
        case .string(let v): return .string(v)
        case .int(let v): return .int(v)
        case .unsignedInt(let v): return .unsignedInt(v)
        case .double(let v): return .double(v)
        case .bool(let v): return .bool(v)
        case .array(let items): return .array(items.map(toPluginCommandValue))
        case .object(let map): return .object(map.mapValues(toPluginCommandValue))
        case .null: return .null
        }
    }

    static func toPluginCommandParameter(_ param: SpitiExtensionPoints.CommandParameter) -> SpitiPluginKit.CommandParameter {
        let kind: SpitiPluginKit.CommandParameter.Kind
        switch param.kind {
        case .entity: kind = .entity
        case .path: kind = .path
        case .text: kind = .text
        }
        return SpitiPluginKit.CommandParameter(
            id: param.id,
            placeholder: param.placeholder,
            kind: kind,
            semanticType: SpitiPluginKit.CommandSemanticType(rawValue: param.semanticType.rawValue),
            isOptional: param.isOptional,
            defaultValue: param.defaultValue.map(toPluginCommandValue),
            allowedValues: param.allowedValues?.map(toPluginCommandValue),
            implicitInput: param.implicitInput == .invocationPath ? .invocationPath : nil,
            reuse: param.reuse == .perInvocation ? .perInvocation : nil,
            definesDynamicParameters: param.definesDynamicParameters,
            completionDependencyIDs: param.completionDependencyIDs,
            acceptsFreeformPath: param.acceptsFreeformPath,
            acceptsLauncherText: param.acceptsLauncherText,
            allowsMultiple: param.allowsMultiple
        )
    }

    static func toPluginOutputField(_ field: SpitiExtensionPoints.CommandOutputField) -> PluginCommandOutputField {
        PluginCommandOutputField(
            id: field.id,
            label: field.label,
            semanticType: SpitiPluginKit.CommandSemanticType(rawValue: field.semanticType.rawValue),
            mayBeMissing: field.mayBeMissing
        )
    }

    @MainActor
    static func toExtensionSceneRouter(_ router: ScenePluginRouter) -> SceneRouter {
        SceneRouter(
            openPath: { path, disposition in
                router.openPath(path, toPluginDisposition(disposition))
            },
            openURL: { url in
                router.openURL(url)
            },
            openPane: { descriptor, capabilities, disposition, revealIfOpen in
                let target = PluginNavigationTarget(
                    descriptor: toPluginPaneDescriptor(descriptor),
                    capabilities: toPluginCapabilities(capabilities)
                )
                return router.openPluginTarget(target, toPluginDisposition(disposition), revealIfOpen)
            },
            updatePaneTitle: { paneID, title in
                router.updatePluginPane(paneID, title)
            },
            closePane: { paneID in
                router.closePluginPane(paneID)
            },
            ownsPane: { paneID in
                router.ownsPane(paneID)
            },
            selectedLogicalPath: {
                router.selectedLogicalPath()
            },
            presentSheet: { view, onDismiss in
                router.presentSheet(IdentifiedPluginSheet(view: view, onDismiss: onDismiss))
            },
            dismissSheet: {
                router.dismissSheet()
            }
        )
    }
}

/// Bridges an `ExtensionHost.commands` `RegisteredLauncherCommand` into `PluginLauncherRegistration`
/// so the existing launcher/command catalog serves `SpitiModule` commands seamlessly in Slice 2.
@MainActor
final class ExtensionCommandProviderAdapter: PluginLauncherCommandProviding {
    let pluginID: String
    let displayName: String
    private let canonicalCommandID: String
    private weak var extensionHost: ExtensionHost?

    init(moduleID: String, displayName: String, canonicalCommandID: String, extensionHost: ExtensionHost) {
        self.pluginID = moduleID
        self.displayName = displayName
        self.canonicalCommandID = canonicalCommandID
        self.extensionHost = extensionHost
    }

    func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] { [] }

    func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: SpitiPluginKit.CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion] {
        guard let extensionHost else { return [] }
        let extDeps = dependencyValues.mapValues(ExtensionHostConversions.toExtensionCommandValue)
        let results = await extensionHost.commands.completeArgument(
            canonicalCommandID: canonicalCommandID,
            parameterID: parameterID,
            query: query,
            dependencyValues: extDeps
        )
        return results.map {
            PluginCommandCompletion(
                id: $0.id,
                title: $0.title,
                subtitle: $0.subtitle,
                systemImage: $0.systemImage,
                badge: $0.badge,
                section: $0.section
            )
        }
    }

    func dynamicParameters(
        for commandID: String,
        selectorParameterID: String,
        selectorValue: SpitiPluginKit.CommandValue,
        context: any PluginHostContext
    ) async -> SpitiPluginKit.DynamicParameterGroup {
        guard let extensionHost else {
            return SpitiPluginKit.DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        let group = await extensionHost.commands.dynamicParameters(
            for: canonicalCommandID,
            selectorParameterID: selectorParameterID,
            selectorValue: ExtensionHostConversions.toExtensionCommandValue(selectorValue)
        )
        return SpitiPluginKit.DynamicParameterGroup(
            parentParameterID: group.parentParameterID,
            parameters: group.parameters.map(ExtensionHostConversions.toPluginCommandParameter)
        )
    }

    func displayTitle(
        for commandID: String,
        parameterID: String,
        value: SpitiPluginKit.CommandValue,
        context: any PluginHostContext
    ) -> String? {
        extensionHost?.commands.displayTitle(
            for: canonicalCommandID,
            parameterID: parameterID,
            value: ExtensionHostConversions.toExtensionCommandValue(value)
        )
    }
}

@MainActor
extension PluginLauncherRegistration {
    static func fromExtensionCommand(
        _ registered: RegisteredLauncherCommand,
        extensionHost: ExtensionHost
    ) -> PluginLauncherRegistration {
        let cmd = registered.command
        let registration: PluginLauncherCommand.Registration
        if let headless = cmd.headlessAction {
            registration = .headless(PluginHeadlessAction(
                pluginID: headless.moduleID,
                actionID: headless.actionID,
                canonicalID: headless.canonicalID,
                outputFields: headless.outputFields.map(ExtensionHostConversions.toPluginOutputField)
            ))
        } else {
            registration = .local(
                id: cmd.id,
                outputFields: cmd.outputFields.map(ExtensionHostConversions.toPluginOutputField)
            )
        }
        let bridgedCommand = PluginLauncherCommand(
            registration: registration,
            title: cmd.title,
            subtitle: cmd.subtitle,
            systemImage: cmd.systemImage,
            parameterSummary: cmd.parameterSummary,
            parameters: cmd.parameters.map(ExtensionHostConversions.toPluginCommandParameter),
            supportsPipelineExecution: cmd.supportsPipelineExecution,
            requiresInteractiveUI: cmd.requiresInteractiveUI,
            requiresMountedEditor: cmd.requiresMountedEditor,
            perform: { invocation in
                let extInvocation = CommandInvocation(
                    logicalPath: invocation.logicalPath,
                    selection: invocation.selection.map(ExtensionHostConversions.toExtensionSelection),
                    invocationContext: invocation.invocationContext.map(ExtensionHostConversions.toExtensionCommandValue),
                    arguments: invocation.arguments.mapValues(ExtensionHostConversions.toExtensionCommandValue)
                )
                let result = try await cmd.perform(extInvocation)
                return result.map(ExtensionHostConversions.toPluginCommandValue)
            }
        )
        let adapter = ExtensionCommandProviderAdapter(
            moduleID: registered.moduleID,
            displayName: registered.displayName,
            canonicalCommandID: registered.canonicalCommandID,
            extensionHost: extensionHost
        )
        let hostCanonicalID = registered.canonicalCommandID.hasPrefix("plugin.")
            ? registered.canonicalCommandID
            : "plugin.\(registered.canonicalCommandID)"
        return PluginLauncherRegistration(
            pluginID: registered.moduleID,
            pluginDisplayName: registered.displayName,
            canonicalCommandID: hostCanonicalID,
            command: bridgedCommand,
            provider: adapter
        )
    }
}

/// Thin adapter owning `SpitiExtensionPoints.ExtensionHost` inside `SpitiPluginHost`.
@MainActor
final class ExtensionHostAdapter {
    let host: ExtensionHost
    private weak var pluginHost: SpitiPluginHost?
    private var sidebarCancellable: AnyCancellable?
    private(set) var sidebarAccessories: [HostSidebarAccessory] = []
    var onSidebarAccessoriesChanged: (() -> Void)?

    init(
        pluginHost: SpitiPluginHost,
        sidebarAccessoriesEnabled: Bool,
        registerCompiledModules: Bool,
        processResources: ModuleProcessResources = SpitiModules.sharedProcessResources
    ) {
        self.pluginHost = pluginHost
        let services = SpitiServices(
            workspace: ExtensionWorkspaceServiceBridge(host: pluginHost),
            editor: ExtensionEditorServiceBridge(host: pluginHost),
            store: ExtensionStoreServiceBridge(host: pluginHost)
        )
        self.host = ExtensionHost(
            services: services,
            processResources: processResources,
            sidebarAccessoriesEnabled: sidebarAccessoriesEnabled
        )
        self.host.urls.linkInvalidator.onInvalidate = { [weak pluginHost] in
            pluginHost?.invalidateLinkPresentations()
        }
        if registerCompiledModules {
            SpitiModules.registerAll(
                into: self.host,
                padStoreProvider: { [weak pluginHost] in
                    guard let peer = pluginHost?.hostStore?.notes else { return nil }
                    return PadStoreBridge(store: peer.padStore(), host: pluginHost)
                },
                mosaicoClientProvider: { [weak pluginHost] moduleID in
                    guard let peer = pluginHost?.hostStore?.notes else { return nil }
                    return MosaicoClientBridge(client: peer.mosaicoClient(), host: pluginHost, moduleID: moduleID)
                }
            )
        }
        self.sidebarCancellable = self.host.chrome.sidebarAccessoriesSubject.sink { [weak self] items in
            guard let self else { return }
            self.sidebarAccessories = items.map(ExtensionHostConversions.toPluginSidebarAccessory)
            self.onSidebarAccessoriesChanged?()
        }
    }

    func notifyWorkspaceAttached(groupID: String) {
        host.notifyWorkspaceAttached(WorkspaceAttachment(groupID: groupID))
    }

    func shutdown() {
        sidebarCancellable?.cancel()
        sidebarCancellable = nil
        sidebarAccessories = []
        host.shutdown()
    }

    func registerScene(id: String, router: ScenePluginRouter, token: UUID) {
        host.registerScene(id: id, router: ExtensionHostConversions.toExtensionSceneRouter(router), token: token)
    }

    func unregisterScene(id: String, token: UUID) {
        host.unregisterScene(id: id, token: token)
    }

    func withCommandScene<T>(_ sceneID: String, perform body: () throws -> T) rethrows -> T {
        try host.withCommandScene(sceneID, operation: body)
    }

    func withCommandScene<T>(_ sceneID: String, perform body: () async throws -> T) async rethrows -> T {
        try await host.withCommandScene(sceneID, operation: body)
    }

    private var sidebarAccessoriesActive = false

    func setSidebarAccessoriesActive(_ active: Bool) {
        guard sidebarAccessoriesActive != active else { return }
        sidebarAccessoriesActive = active
        if active {
            host.chrome.acquireSidebarAccessoryObserver()
        } else {
            host.chrome.releaseSidebarAccessoryObserver()
            sidebarAccessories = []
        }
    }

    func appSettingsEntries() -> [PluginAppSettingsEntry] {
        host.chrome.appSettingsEntries().map(ExtensionHostConversions.toPluginAppSettingsEntry)
    }

    func makePaneView(paneID: UUID, descriptor: PluginPaneDescriptor, isActive: Bool) -> AnyView? {
        guard let extDescriptor = ExtensionHostConversions.toExtensionPaneDescriptor(descriptor, panes: host.panes) else {
            return nil
        }
        let rawContext = RawPaneContext(
            paneID: paneID,
            isActive: isActive,
            updateTitle: { [weak pluginHost] title in
                pluginHost?.updatePluginPane(paneID: paneID, title: title)
            },
            close: { [weak pluginHost] in
                pluginHost?.closePluginPane(paneID: paneID)
            }
        )
        return host.panes.makeView(descriptor: extDescriptor, rawContext: rawContext)
    }

    func panePresentation(paneID: UUID, descriptor: PluginPaneDescriptor) -> PluginPanePresentation? {
        guard let extDescriptor = ExtensionHostConversions.toExtensionPaneDescriptor(descriptor, panes: host.panes) else {
            return nil
        }
        let presentation = host.panes.presentation(paneID: paneID, descriptor: extDescriptor)
        return PluginPanePresentation(
            subtitle: presentation.subtitle,
            icon: ExtensionHostConversions.toPluginIcon(presentation.icon)
        )
    }

    func duplicateDescriptorForSplit(sourcePaneID: UUID, descriptor: PluginPaneDescriptor) -> PluginPaneDescriptor? {
        guard let extDescriptor = ExtensionHostConversions.toExtensionPaneDescriptor(descriptor, panes: host.panes),
              let duplicated = host.panes.duplicateForSplit(sourcePaneID: sourcePaneID, descriptor: extDescriptor) else {
            return nil
        }
        return ExtensionHostConversions.toPluginPaneDescriptor(duplicated)
    }

    func notifyPanesClosed(_ paneIDs: [UUID]) {
        host.panes.notifyClosed(paneIDs)
    }

    func resolveURL(_ url: URL) -> PluginURLResolution {
        ExtensionHostConversions.toPluginURLResolution(host.urls.resolve(url))
    }

    func linkPresentation(for url: URL) -> PluginLinkPresentation? {
        host.urls.linkPresentation(for: url).map(ExtensionHostConversions.toPluginLinkPresentation)
    }

    func launcherRegistrations() -> [PluginLauncherRegistration] {
        host.commands.allCommands().map {
            PluginLauncherRegistration.fromExtensionCommand($0, extensionHost: host)
        }
    }

    func validatedLauncherRegistrations() throws -> [PluginLauncherRegistration] {
        try host.commands.validatedCommands().map {
            PluginLauncherRegistration.fromExtensionCommand($0, extensionHost: host)
        }
    }
}
