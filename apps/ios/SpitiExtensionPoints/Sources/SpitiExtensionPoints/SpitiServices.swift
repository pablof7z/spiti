import Foundation
import SwiftUI

/// Focused host service facades passed into every workspace-scoped `ExtensionHost`.
/// Note: `navigation: any NavigationService` is owned directly by `ExtensionHost` (`host.navigation`)
/// over its `ExtensionSceneRegistry<SceneRouter>`, avoiding any init cycle.
@MainActor
public final class SpitiServices {
    public let workspace: any WorkspaceService
    public let editor: any EditorService
    public let store: any StoreService

    public init(
        workspace: (any WorkspaceService)? = nil,
        editor: (any EditorService)? = nil,
        store: (any StoreService)? = nil
    ) {
        self.workspace = workspace ?? NoopWorkspaceService()
        self.editor = editor ?? NoopEditorService()
        self.store = store ?? NoopStoreService()
    }
}

@MainActor
public protocol WorkspaceService: AnyObject {
    var activeGroupID: String? { get }
    var selectedLogicalPath: String? { get }
    var groupMembers: [GroupMember] { get }

    func pathExists(_ logicalPath: String) -> Bool
    func workspaceURI(forLogicalPath logicalPath: String) -> String?
    func noteSummary(for logicalPath: String) -> NoteSummary?
    func noteBody(for logicalPath: String) -> String?
    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)]
    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> NoteSummary?
    func noteIcon(for logicalPath: String) -> ExtensionIcon?
    func searchNotes(query: String, limit: Int) -> [NoteSummary]
    func setNoteProperty(for logicalPath: String, key: String, value: String) throws
    func removeNoteProperty(for logicalPath: String, key: String) throws
    @discardableResult func createNote(at logicalPath: String, content: String) throws -> String
    func canArchive(_ logicalPath: String) -> Bool
    func setArchived(_ archived: Bool, for logicalPath: String) throws

    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> GroupMember
    func removeGroupMember(id: String) throws

    func readGroupModuleSettings<T: Decodable>(_ type: T.Type, moduleID: String) -> T?
    func mutateGroupModuleSettings<T: Codable>(
        _ type: T.Type,
        moduleID: String,
        defaultValue: @autoclosure () -> T,
        mutate: (inout T) -> Void
    ) throws

    func mountPoints(for moduleID: String) -> [MountPoint]
    func mountBindings(for moduleID: String) -> [MountBinding]
    func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> VirtualPage
    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String
    func saveMountBinding(_ binding: MountBinding, expectedGroupID: String) async throws -> MountBinding
    func removeMount(id: String) throws
    func invalidateVirtualMounts(for moduleID: String)
}

@MainActor
public protocol NavigationService: AnyObject {
    func openPath(_ logicalPath: String, disposition: Disposition?)
    func openURL(_ url: URL)
    func openSystemURL(_ url: URL)
    @discardableResult
    func openPane(
        _ descriptor: PaneDescriptor,
        capabilities: OpenTargetCapabilities,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String?
    func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?)
    func dismissSheet()
}

@MainActor
public protocol EditorService: AnyObject {
    var currentSelection: EditorSelection? { get }
    var currentUserName: String { get }
    func selection(in origin: EditorOrigin, logicalPath: String) -> EditorSelection?
    func editorToolbarMode(for logicalPath: String) -> ScopedID?
    func setEditorToolbarMode(_ mode: ScopedID?, logicalPath: String)
    func invalidateEditorToolbar()
    func invalidateDecorations(for logicalPath: String)
    func invalidateAnchoredBlocks(for logicalPath: String)
    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool)
    func revealDecoration(_ key: ScopedID, range: Range<Int>, in origin: EditorOrigin, logicalPath: String) -> Bool
    func focusEditorDecoration(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String)
    func focusAnchoredBlock(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String) -> Bool
    @discardableResult
    func presentEditorOverlay(
        _ overlay: EditorOverlay,
        from selection: EditorSelection,
        onDismiss: (@MainActor () -> Void)?
    ) -> Bool
    func markdownComposer(
        text: Binding<String>,
        placeholder: String,
        logicalPath: String,
        session: MarkdownComposerSession,
        autoFocus: Bool,
        showsFormattingToolbar: Bool,
        onFocusChanged: @escaping (Bool) -> Void
    ) -> AnyView
}

/// Pure-Swift store service (zero dependency on `NotesPeer`).
@MainActor
public protocol StoreService: AnyObject {
    var localStore: SpitiLocalStore { get }
    func observeNoteReview(for logicalPath: String) -> NoteReviewObservation
}

// MARK: - Default Noop Implementations (for tests & lightweight previews)

@MainActor
open class NoopWorkspaceService: WorkspaceService {
    open var activeGroupID: String? { nil }
    open var selectedLogicalPath: String? { nil }
    open var groupMembers: [GroupMember] { [] }

    public init() {}

    open func pathExists(_ logicalPath: String) -> Bool { false }
    open func workspaceURI(forLogicalPath logicalPath: String) -> String? { nil }
    open func noteSummary(for logicalPath: String) -> NoteSummary? { nil }
    open func noteBody(for logicalPath: String) -> String? { nil }
    open func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] { [] }
    open func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> NoteSummary? { nil }
    open func noteIcon(for logicalPath: String) -> ExtensionIcon? { nil }
    open func searchNotes(query: String, limit: Int) -> [NoteSummary] { [] }
    open func setNoteProperty(for logicalPath: String, key: String, value: String) throws {}
    open func removeNoteProperty(for logicalPath: String, key: String) throws {}
    @discardableResult open func createNote(at logicalPath: String, content: String) throws -> String { logicalPath }
    open func canArchive(_ logicalPath: String) -> Bool { false }
    open func setArchived(_ archived: Bool, for logicalPath: String) throws {}
    open func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> GroupMember {
        GroupMember(id: stableKey, name: name, detail: detail)
    }
    open func removeGroupMember(id: String) throws {}
    open func readGroupModuleSettings<T: Decodable>(_ type: T.Type, moduleID: String) -> T? { nil }
    open func mutateGroupModuleSettings<T: Codable>(
        _ type: T.Type,
        moduleID: String,
        defaultValue: @autoclosure () -> T,
        mutate: (inout T) -> Void
    ) throws {
        var value = defaultValue()
        mutate(&value)
    }
    open func mountPoints(for moduleID: String) -> [MountPoint] { [] }
    open func mountBindings(for moduleID: String) -> [MountBinding] { [] }
    open func listVirtualChildren(at logicalPath: String, cursor: String?, limit: UInt32) async throws -> VirtualPage {
        VirtualPage()
    }
    open func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String { path }
    open func saveMountBinding(_ binding: MountBinding, expectedGroupID: String) async throws -> MountBinding { binding }
    public func removeMount(id: String) throws {}
    public func invalidateVirtualMounts(for moduleID: String) {}
}

@MainActor
public final class NoopNavigationService: NavigationService {
    public init() {}
    public func openPath(_ logicalPath: String, disposition: Disposition?) {}
    public func openURL(_ url: URL) {}
    public func openSystemURL(_ url: URL) {}
    @discardableResult
    public func openPane(
        _ descriptor: PaneDescriptor,
        capabilities: OpenTargetCapabilities,
        disposition: Disposition?,
        revealIfOpen: Bool
    ) -> String? { nil }
    public func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?) { onDismiss?() }
    public func dismissSheet() {}
}

@MainActor
public final class NoopEditorService: EditorService {
    public var currentSelection: EditorSelection? { nil }
    public var currentUserName: String { "" }

    public init() {}

    public func selection(in origin: EditorOrigin, logicalPath: String) -> EditorSelection? { nil }
    public func editorToolbarMode(for logicalPath: String) -> ScopedID? { nil }
    public func setEditorToolbarMode(_ mode: ScopedID?, logicalPath: String) {}
    public func invalidateEditorToolbar() {}
    public func invalidateDecorations(for logicalPath: String) {}
    public func invalidateAnchoredBlocks(for logicalPath: String) {}
    public func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {}
    public func revealDecoration(_ key: ScopedID, range: Range<Int>, in origin: EditorOrigin, logicalPath: String) -> Bool { false }
    public func focusEditorDecoration(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String) {}
    public func focusAnchoredBlock(_ key: ScopedID, in origin: EditorOrigin, logicalPath: String) -> Bool { false }
    @discardableResult
    public func presentEditorOverlay(
        _ overlay: EditorOverlay,
        from selection: EditorSelection,
        onDismiss: (@MainActor () -> Void)?
    ) -> Bool { false }
    public func markdownComposer(
        text: Binding<String>,
        placeholder: String,
        logicalPath: String,
        session: MarkdownComposerSession,
        autoFocus: Bool,
        showsFormattingToolbar: Bool,
        onFocusChanged: @escaping (Bool) -> Void
    ) -> AnyView {
        AnyView(EmptyView())
    }
}

@MainActor
public final class NoopStoreService: StoreService {
    public let localStore: SpitiLocalStore

    public init(localStore: SpitiLocalStore? = nil) {
        self.localStore = localStore ?? SpitiLocalStore(secrets: InMemorySecretStorage())
    }

    public func observeNoteReview(for logicalPath: String) -> NoteReviewObservation {
        NoteReviewObservation()
    }
}
