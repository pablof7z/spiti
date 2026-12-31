import Foundation
import SwiftUI

/// Single entry point for every first-party feature module.
public protocol SpitiModule {
    var id: String { get }
    @MainActor func register(into host: ExtensionHost)
}

/// Process-scoped bag for cross-workspace live resources (e.g. tmux sessions, TTS29 bridge).
/// Owned by `SpitiApp` in production and instantiated fresh per test — zero global static pools.
@MainActor
public final class ModuleProcessResources {
    private var storage: [ObjectIdentifier: AnyObject] = [:]
    private var teardowns: [@MainActor () -> Void] = []

    public init() {}

    public func resource<T: AnyObject>(
        _ type: T.Type,
        make: () -> T,
        onTeardown: @escaping @MainActor (T) -> Void = { _ in }
    ) -> T {
        let key = ObjectIdentifier(type)
        if let existing = storage[key] as? T {
            return existing
        }
        let created = make()
        storage[key] = created
        teardowns.append { onTeardown(created) }
        return created
    }

    public func existingResource<T: AnyObject>(_ type: T.Type) -> T? {
        storage[ObjectIdentifier(type)] as? T
    }

    public func teardownAll() {
        for teardown in teardowns {
            teardown()
        }
        teardowns.removeAll()
        storage.removeAll()
    }
}

/// Pure-Swift metadata describing an attached workspace/group revision (no `NotesPeer` import).
public struct WorkspaceAttachment: Equatable, Sendable {
    public let groupID: String
    public let incarnation: UUID

    public init(groupID: String, incarnation: UUID = UUID()) {
        self.groupID = groupID
        self.incarnation = incarnation
    }
}

/// Token-guarded per-scene registry ensuring stale SwiftUI `.onDisappear` callbacks
/// never unregister a newly mounted replacement scene with the same `id`.
@MainActor
public final class ExtensionSceneRegistry<Value> {
    private struct Slot {
        let token: UUID
        let value: Value
    }

    private var slotsByID: [String: Slot] = [:]
    private var order: [String] = []

    public init() {}

    @discardableResult
    public func register(id: String, value: Value, token: UUID = UUID()) -> UUID {
        slotsByID[id] = Slot(token: token, value: value)
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        return token
    }

    public func unregister(id: String, token: UUID) {
        guard let existing = slotsByID[id], existing.token == token else { return }
        slotsByID.removeValue(forKey: id)
        order.removeAll { $0 == id }
    }

    public func value(for id: String) -> Value? {
        slotsByID[id]?.value
    }

    public func token(for id: String) -> UUID? {
        slotsByID[id]?.token
    }

    public var activeOrFirst: Value? {
        for id in order {
            if let value = slotsByID[id]?.value {
                return value
            }
        }
        return nil
    }

    public var activeOrFirstBinding: (id: String, token: UUID, value: Value)? {
        for id in order {
            if let slot = slotsByID[id] {
                return (id, slot.token, slot.value)
            }
        }
        return nil
    }

    public var allValues: [Value] {
        order.compactMap { slotsByID[$0]?.value }
    }
}

/// Per-window/scene navigation & sheet router registered by each `WorkspaceRootView`.
@MainActor
public struct SceneRouter {
    public let openPath: (_ logicalPath: String, _ disposition: Disposition?) -> Void
    public let openURL: (_ url: URL) -> Void
    public let openSystemURL: (_ url: URL) -> Void
    public let openPane: (_ descriptor: PaneDescriptor, _ capabilities: OpenTargetCapabilities, _ disposition: Disposition?, _ revealIfOpen: Bool) -> String?
    public let updatePaneTitle: (_ paneID: UUID, _ title: String?) -> Void
    public let updatePanePayload: (_ paneID: UUID, _ payloadJSON: String) -> Void
    public let closePane: (_ paneID: UUID) -> Void
    public let ownsPane: (_ paneID: UUID) -> Bool
    public let selectedLogicalPath: () -> String?
    public let presentSheet: (_ view: AnyView, _ onDismiss: (@MainActor () -> Void)?) -> Void
    public let dismissSheet: () -> Void

    public init(
        openPath: @escaping (_ logicalPath: String, _ disposition: Disposition?) -> Void = { _, _ in },
        openURL: @escaping (_ url: URL) -> Void = { _ in },
        openSystemURL: ((_ url: URL) -> Void)? = nil,
        openPane: @escaping (_ descriptor: PaneDescriptor, _ capabilities: OpenTargetCapabilities, _ disposition: Disposition?, _ revealIfOpen: Bool) -> String? = { _, _, _, _ in nil },
        updatePaneTitle: @escaping (_ paneID: UUID, _ title: String?) -> Void = { _, _ in },
        updatePanePayload: @escaping (_ paneID: UUID, _ payloadJSON: String) -> Void = { _, _ in },
        closePane: @escaping (_ paneID: UUID) -> Void = { _ in },
        ownsPane: @escaping (_ paneID: UUID) -> Bool = { _ in false },
        selectedLogicalPath: @escaping () -> String? = { nil },
        presentSheet: ((_ view: AnyView, _ onDismiss: (@MainActor () -> Void)?) -> Void)? = nil,
        dismissSheet: @escaping () -> Void = {}
    ) {
        self.openPath = openPath
        self.openURL = openURL
        self.openSystemURL = openSystemURL ?? openURL
        self.openPane = openPane
        self.updatePaneTitle = updatePaneTitle
        self.updatePanePayload = updatePanePayload
        self.closePane = closePane
        self.ownsPane = ownsPane
        self.selectedLogicalPath = selectedLogicalPath
        self.presentSheet = presentSheet ?? { _, onDismiss in onDismiss?() }
        self.dismissSheet = dismissSheet
    }
}

/// Workspace-scoped container of 5 typed sub-registries + `virtualMounts` hook.
/// Not an `ObservableObject` — never triggers root view invalidation.
@MainActor
public final class ExtensionHost {
    public let services: SpitiServices
    public let processResources: ModuleProcessResources
    public let sidebarAccessoriesEnabled: Bool

    public let panes = PaneRegistry()
    public let urls = URLRouteRegistry()
    public let commands = CommandRegistry()
    public let editor = EditorExtensionRegistry()
    public let chrome = ChromeRegistry()
    public let virtualMounts = VirtualMountRegistry()

    private struct CommandSceneBinding: Equatable, Sendable {
        let id: String
        let token: UUID?
    }

    private let sceneRegistry = ExtensionSceneRegistry<SceneRouter>()
    @TaskLocal private static var activeCommandSceneBinding: CommandSceneBinding?
    private var attachHandlers: [@MainActor (WorkspaceAttachment) -> Void] = []
    private var shutdownHandlers: [@MainActor () -> Void] = []
    public private(set) var isShutDown = false

    public lazy var navigation: any NavigationService = HostSceneNavigationService(host: self)

    public init(
        services: SpitiServices? = nil,
        processResources: ModuleProcessResources? = nil,
        sidebarAccessoriesEnabled: Bool = true
    ) {
        self.services = services ?? SpitiServices()
        self.processResources = processResources ?? ModuleProcessResources()
        self.sidebarAccessoriesEnabled = sidebarAccessoriesEnabled
    }

    public func register(_ module: any SpitiModule) {
        module.register(into: self)
    }

    // MARK: - Multi-Window Scene Routing

    @discardableResult
    public func registerScene(id: String, router: SceneRouter, token: UUID = UUID()) -> UUID {
        sceneRegistry.register(id: id, value: router, token: token)
    }

    public func unregisterScene(id: String, token: UUID) {
        sceneRegistry.unregister(id: id, token: token)
    }

    public func sceneRouter(for id: String? = nil) -> SceneRouter? {
        resolvedSceneBinding(for: id)?.router
    }

    fileprivate func resolvedSceneBinding(for id: String? = nil) -> (id: String, token: UUID, router: SceneRouter)? {
        if let explicitID = id {
            guard let token = sceneRegistry.token(for: explicitID),
                  let router = sceneRegistry.value(for: explicitID) else {
                return nil
            }
            return (explicitID, token, router)
        }
        if let binding = Self.activeCommandSceneBinding {
            guard let boundToken = binding.token,
                  sceneRegistry.token(for: binding.id) == boundToken,
                  let router = sceneRegistry.value(for: binding.id) else {
                return nil
            }
            return (binding.id, boundToken, router)
        }
        guard let active = sceneRegistry.activeOrFirstBinding else { return nil }
        return (active.id, active.token, active.value)
    }

    fileprivate func sceneRouter(id: String, token: UUID) -> SceneRouter? {
        guard sceneRegistry.token(for: id) == token else { return nil }
        return sceneRegistry.value(for: id)
    }

    public func sceneRouter(owningPane paneID: UUID) -> SceneRouter? {
        if let owner = sceneRegistry.allValues.first(where: { $0.ownsPane(paneID) }) {
            return owner
        }
        return sceneRouter()
    }

    public func withCommandScene<T>(
        _ sceneID: String,
        operation: () async throws -> T
    ) async rethrows -> T {
        let binding = CommandSceneBinding(id: sceneID, token: sceneRegistry.token(for: sceneID))
        return try await Self.$activeCommandSceneBinding.withValue(binding, operation: operation)
    }

    public func withCommandScene<T>(
        _ sceneID: String,
        operation: () throws -> T
    ) rethrows -> T {
        let binding = CommandSceneBinding(id: sceneID, token: sceneRegistry.token(for: sceneID))
        return try Self.$activeCommandSceneBinding.withValue(binding, operation: operation)
    }

    // MARK: - Workspace Lifecycle

    public func onWorkspaceAttached(_ handler: @escaping @MainActor (WorkspaceAttachment) -> Void) {
        attachHandlers.append(handler)
    }

    public func notifyWorkspaceAttached(_ attachment: WorkspaceAttachment) {
        guard !isShutDown else { return }
        for handler in attachHandlers {
            handler(attachment)
        }
    }

    public func onShutdown(_ handler: @escaping @MainActor () -> Void) {
        shutdownHandlers.append(handler)
    }

    public func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        chrome.deactivateSidebarAccessories()
        attachHandlers.removeAll()
        for handler in shutdownHandlers {
            handler()
        }
        shutdownHandlers.removeAll()
    }
}

@MainActor
private final class HostSceneNavigationService: NavigationService {
    private weak var host: ExtensionHost?
    private var presentedSheetScene: (id: String, token: UUID)?

    init(host: ExtensionHost) {
        self.host = host
    }

    func openPath(_ logicalPath: String, disposition: Disposition?) {
        host?.sceneRouter()?.openPath(logicalPath, disposition)
    }

    func openURL(_ url: URL) {
        host?.sceneRouter()?.openURL(url)
    }

    func openSystemURL(_ url: URL) {
        host?.sceneRouter()?.openSystemURL(url)
    }

    @discardableResult
    func openPane(
        _ descriptor: PaneDescriptor,
        capabilities: OpenTargetCapabilities,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? {
        host?.sceneRouter()?.openPane(descriptor, capabilities, disposition, revealIfOpen)
    }

    func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?) {
        guard let binding = host?.resolvedSceneBinding() else {
            onDismiss?()
            return
        }
        let sceneID = binding.id
        let sceneToken = binding.token
        presentedSheetScene = (id: sceneID, token: sceneToken)
        binding.router.presentSheet(view) { [weak self] in
            if let current = self?.presentedSheetScene,
               current.id == sceneID,
               current.token == sceneToken {
                self?.presentedSheetScene = nil
            }
            onDismiss?()
        }
    }

    func dismissSheet() {
        if let presented = presentedSheetScene {
            presentedSheetScene = nil
            if let router = host?.sceneRouter(id: presented.id, token: presented.token) {
                router.dismissSheet()
                return
            }
        }
        host?.sceneRouter()?.dismissSheet()
    }
}

private struct ExtensionNavigationEnvironmentKey: EnvironmentKey {
    static var defaultValue: (any NavigationService)? { nil }
}

public extension EnvironmentValues {
    @MainActor
    var extensionNavigation: any NavigationService {
        get { self[ExtensionNavigationEnvironmentKey.self] ?? NoopNavigationService() }
        set { self[ExtensionNavigationEnvironmentKey.self] = newValue }
    }
}
