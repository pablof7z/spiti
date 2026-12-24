import Combine
import Foundation
import NotesPeer
import os
import SpitiPluginKit
import UIKit

enum WorkspaceWriteError: LocalizedError, Equatable {
    case noteNotFound(String)
    case noteAlreadyExists(String)
    case invalidPath(String)
    case readOnlyPropertyKey(String)
    case propertiesNotEditable(String)
    case cannotArchiveRoot
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noteNotFound(let path):
            return "Note not found: \(path)"
        case .noteAlreadyExists(let path):
            return "A note already exists at \(path)."
        case .invalidPath(let detail):
            return detail
        case .readOnlyPropertyKey(let key):
            return "`\(key)` is managed by the workspace or a plugin and cannot be edited in frontmatter."
        case .propertiesNotEditable(let path):
            return "Properties cannot be edited for \(path)."
        case .cannotArchiveRoot:
            return "The Home note cannot be archived."
        case .saveFailed(let detail):
            return detail
        }
    }
}

enum WorkspacePropertyMutation: Equatable {
    case set(key: String, value: String?, propertyType: PropertyType? = nil, renaming: String? = nil)
    case upsert(key: String, value: String?, propertyType: PropertyType? = nil)
    case remove(key: String)
    case setIcon(String?)
    case setArchived(Bool)
    case setTemplateVariables([TemplateVariable], replacing: [TemplateVariable])

    func receipt(for savedSource: String) -> NotePropertiesView.ChangeReceipt {
        if case .setTemplateVariables = self {
            return .templateVariables(NoteDocument(savedSource).templateVariables)
        }
        return .updated
    }
}

enum WorkspaceResolvedTarget: Equatable {
    case root
    case virtualPlugin(logicalPath: String)
    case note(storagePath: String, isArchived: Bool)
    case folder(directoryPath: String, creatableStoragePath: String?)
    case missing(creatableStoragePath: String)
    case storageCollision(occupiedStoragePath: String, ownerLogicalPath: String)
    case invalidPath(detail: String)
}

/// A resolved launch whose template and destination remain owned by the store.
struct TemplateLaunchRequest: Equatable, Sendable {
    let displayName: String
    fileprivate let workspaceSession: UUID
    fileprivate let template: TemplateSnapshot?
    fileprivate let targetDirectory: String
    fileprivate let anchorScopePath: CanonicalLogicalPath
    fileprivate var titleOverride: String? = nil
    fileprivate var overrides: TemplateOverrides? = nil

    var variables: [TemplateVariable] { template?.variables ?? [] }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var paths: [String] = []
    private(set) var revisionTick = 0
    /// Fires when a local plain-prose edit updates note body text without affecting
    /// sidebar, frontmatter, todos, topology, or views, so global `@ObservedObject`
    /// views (like `WorkspaceSplitView` and its Catalyst toolbar) avoid re-rendering.
    let plainProseEditSubject = PassthroughSubject<Set<String>, Never>()
    var onWorkspaceIndexDidChange: (() -> Void)?
    let noteIndexDidChange = PassthroughSubject<Void, Never>()
    private(set) var workspaceMetadataRevision = 0
    let workspaceMetadataRevisionSubject = PassthroughSubject<Int, Never>()
    private(set) var sidebarRevisionTick = 0
    private(set) var todosRevisionTick = 0
    private(set) var viewsDefinitionRevisionTick = 0
    private(set) var linkMetadataTick = 0
    private(set) var directoryTopologyRevision = 0
    private(set) var pinnedViewSummariesTick = 0

    private func bumpRevisionTick(notifyUI: Bool = true) {
        if notifyUI {
            objectWillChange.send()
        }
        revisionTick += 1
    }

    private func emitWorkspaceMetadataRevision() {
        workspaceMetadataRevision += 1
        workspaceMetadataRevisionSubject.send(workspaceMetadataRevision)
    }

    private func notifyMetadataIndexChanged() {
        onWorkspaceIndexDidChange?()
        noteIndexDidChange.send()
        emitWorkspaceMetadataRevision()
    }

    @Published private(set) var pathMetadataTick: UInt64 = 0 {
        didSet {
            guard oldValue != pathMetadataTick else { return }
            emitWorkspaceMetadataRevision()
        }
    }
    @Published private(set) var assetRevisionTick = 0 {
        didSet {
            guard oldValue != assetRevisionTick else { return }
            emitWorkspaceMetadataRevision()
        }
    }
    @Published private(set) var displayName = ""
    @Published private(set) var avatarData: Data?
    @Published private(set) var roster: HouseholdRoster? {
        didSet {
            func memberNames(_ roster: HouseholdRoster?) -> [UUID: String] {
                Dictionary(
                    (roster?.members ?? []).map { ($0.id, $0.name) },
                    uniquingKeysWith: { first, _ in first }
                )
            }
            guard memberNames(oldValue) != memberNames(roster) else { return }
            sidebarRevisionTick += 1
            todosRevisionTick += 1
            linkMetadataTick += 1
            notifyMetadataIndexChanged()
        }
    }
    static let defaultAutoHidePropertyKeys: [String] = ["short-description", "description"]
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "WorkspaceStore")

    private var templateWorkspaceSession = UUID()

    @Published private(set) var groupID: UUID? {
        didSet {
            if groupID != oldValue { templateWorkspaceSession = UUID() }
            cachedResolvedQuickActions.removeAll()
            cachedHiddenSettingsSignature = nil
        }
    }
    @Published private(set) var groupName: String?
    @Published private(set) var autoHidePropertyKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys
    private(set) var folderTitleRules: [String: [String]] = [:]
    @Published private(set) var sharedPathSettings: [String: SettingsNode] = [:] {
        didSet {
            cachedResolvedQuickActions.removeAll()
            cachedHiddenSettingsSignature = nil
        }
    }
    @Published private(set) var layouts: [WorkspaceLayoutDefinition] = [.makeDefault()]
    @Published private(set) var startPageLogicalPath: String = ""
    @Published private(set) var resolvedStartPageStoragePath: String?
    @Published private(set) var localSettings: LocalSettingsDocument = LocalSettingsDocument() {
        didSet {
            cachedResolvedQuickActions.removeAll()
            cachedHiddenSettingsSignature = nil
        }
    }
    @Published private(set) var quickActionsRevisionTick = 0 {
        didSet { cachedResolvedQuickActions.removeAll() }
    }
    @Published var showHiddenPaths: Bool = false {
        didSet {
            guard oldValue != showHiddenPaths else { return }
            sidebarRevisionTick += 1
            todosRevisionTick += 1
            viewsDefinitionRevisionTick += 1
            directoryTopologyRevision += 1
            linkMetadataTick += 1
            pinnedViewSummariesTick += 1
            bumpRevisionTick(notifyUI: true)
            notifyMetadataIndexChanged()
        }
    }
    @Published private(set) var recentSearches: [RecentSearchEntry] = []
    private(set) var pendingPaths: Set<String> = []
    @Published private(set) var unseenPaths: Set<String> = []

    let notes: LocalNotes
    let folder: NotesFolder?
    let isLocalDirectory: Bool
    let markdownFolderURL: URL
    let cacheNamespace: String
    let profileStore: UserProfileStore
    let localSettingsStore: LocalSettingsStore
    let launcherHistory: LauncherHistoryStore
    let launcherPins: LauncherPinStore
    let layoutStore: WorkspaceLayoutStore
    @Published private(set) var folderUnavailable = false
    private let seenStore: SeenChangeStore
    private let recentSearchesStore: RecentSearchesStore
    private var latestNoteFingerprints: [String: SeenNoteFingerprint] = [:]
    private var visibleNoteStack: [(token: UUID, path: String)] = []
    private(set) var isAppActive: Bool = true
    private let beforeSave: ((String) throws -> Void)?
    private var folderWatcher: FolderWatcher?
    private var reconcileTask: Task<Void, Never>?
    private var hasPendingReconcile = false
    private var pendingReconcileForceReload = false
    private var pendingReconcileNotifyExternalEdit = false

    private struct GroupPresenceSnapshot {
        let infoByPath: [String: NotePresenceInfo]
        let activeByPath: [String: [PeerPresence]]
        let revision: Int

        static let empty = GroupPresenceSnapshot(infoByPath: [:], activeByPath: [:], revision: 0)
    }

    private var groupPresence = GroupPresenceSnapshot.empty
    var presenceByPath: [String: NotePresenceInfo] { groupPresence.infoByPath }
    var activePresenceByPath: [String: [PeerPresence]] { groupPresence.activeByPath }
    var groupPresenceTick: Int { groupPresence.revision }
    private var activePresencePropertiesByPath: [String: [String: PropertyObservation]] = [:]
    private var livePluginPropertiesByProvider: [String: [String: [String: PropertyObservation]]] = [:]

    private var liveQueryPropertiesByPath: [String: [String: PropertyObservation]] {
        var rows: [String: [String: PropertyObservation]] = [:]
        for provider in livePluginPropertiesByProvider.keys.sorted() {
            for (path, values) in livePluginPropertiesByProvider[provider, default: [:]] {
                rows[path, default: [:]].merge(values, uniquingKeysWith: { first, _ in first })
            }
        }
        for (path, values) in activePresencePropertiesByPath {
            rows[path, default: [:]].merge(values, uniquingKeysWith: { _, live in live })
        }
        return rows
    }

    func updateGroupPresence(
        infoByPath: [String: NotePresenceInfo],
        activeByPath: [String: [PeerPresence]],
        propertiesByPath: [String: [String: PropertyObservation]] = [:]
    ) {
        let infoChanged = presenceByPath != infoByPath
        let activeChanged = activePresenceByPath != activeByPath
        let normalizedProperties = Dictionary(
            propertiesByPath.compactMap { path, observation in notePath(path).map { ($0, observation) } },
            uniquingKeysWith: { first, _ in first }
        )
        let propertiesChanged = activePresencePropertiesByPath != normalizedProperties
        guard infoChanged || activeChanged || propertiesChanged else { return }
        if infoChanged {
            pinnedViewSummariesTick += 1
        }
        if propertiesChanged {
            activePresencePropertiesByPath = normalizedProperties
            let fieldsByPath = normalizedProperties.mapValues { properties in
                properties.sorted(by: { $0.key < $1.key }).map { key, observation in
                    PathMetadataField(
                        key: key,
                        label: "Active",
                        value: .text(observation.raw),
                        isReadOnly: true,
                        source: .presence
                    )
                }
            }
            pathMetadata.replaceSource(.presence, byPath: fieldsByPath)
            pinnedViewSummariesTick += 1
        }
        groupPresence = GroupPresenceSnapshot(
            infoByPath: infoByPath,
            activeByPath: activeByPath,
            revision: groupPresence.revision + 1
        )
        if propertiesChanged {
            pathMetadataTick &+= 1
        }
        if infoChanged || propertiesChanged {
            scheduleDebouncedPinnedViewSummariesRefresh()
        }
    }

    private var markdown: [String: String] = [:]
    private var editorSnapshots: [String: PeerNoteEditSnapshot] = [:]
    private var createdAtByPath: [String: Date] = [:]
    private var modifiedAtByPath: [String: Date] = [:]
    @Published private(set) var propertyRegistry: PropertyRegistry = .empty
    private var cachedIndexPropertyRegistry: PropertyRegistry?
    private(set) var pathMetadata = PathMetadataStore()
    private static var defaultSidebarAccessoriesEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return !ProcessInfo.isBenchmarkIsolated
            && env["XCTestConfigurationFilePath"] == nil
            && env["SPITI_UI_REVIEW_ID"] == nil
    }

    let pluginHost = SpitiPluginHost(sidebarAccessoriesEnabled: WorkspaceStore.defaultSidebarAccessoriesEnabled)

    func setPropertyType(_ type: PropertyType?, forKey key: String) throws {
        let normalized = PropertySchema.normalizeKey(key)
        guard !normalized.isEmpty, !PropertySchema.isSystemKey(normalized) else {
            throw NoteDocument.EditError.reservedKey
        }
        try notes.setPropertyType(key: normalized, valueType: type?.rawValue)
        localWriteGeneration &+= 1
        try reload()
    }

    func replacePluginMetadata(
        pluginID: String,
        byStoragePath: [String: [PathMetadataField]]
    ) {
        let liveRows = byStoragePath.mapValues { fields in
            Dictionary(fields.compactMap { field -> (String, PropertyObservation)? in
                guard case .text(let raw) = field.value,
                      let descriptor = pluginHost.computedPropertyDescriptor(forKey: field.key) else { return nil }
                let observation = PropertyObservation(
                    raw: raw,
                    propertyType: descriptor.kind == .boolean ? .boolean : .string,
                    provider: .plugin
                )
                return (PropertySchema.normalizeKey(field.key), observation)
            }, uniquingKeysWith: { first, _ in first })
        }.filter { !$0.value.isEmpty }
        let liveChanged = livePluginPropertiesByProvider[pluginID, default: [:]] != liveRows
        let metadataChanged = pathMetadata.replaceSource(.plugin(pluginID), byPath: byStoragePath)
        guard liveChanged || metadataChanged else { return }
        livePluginPropertiesByProvider[pluginID] = liveRows.isEmpty ? nil : liveRows
        pathMetadataTick &+= 1
        pinnedViewSummariesTick &+= 1
    }
    private(set) var assetMetasByLowerPath: [String: PeerAssetMeta] = [:]
    enum ResolvedNoteIcon: Equatable {
        case imageAsset(String)
        case text(String)
    }

    private var folderIconAssetByDirectory: [String: String] = [:]
    private var cachedNoteIconsLinkTick = -1
    private var cachedNoteIconsTopologyTick = -1
    private var cachedNoteIconsAssetTick = -1
    private var cachedNoteIconsByLowerPath: [String: ResolvedNoteIcon] = [:]
    private var cachedNoteIconSourceByLowerPath: [String: String?] = [:]
    private struct FailedDraft {
        let markdown: String
        let editorBase: PeerNoteEditSnapshot?
    }

    private var failedDrafts: [String: FailedDraft] = [:]
    private var failedLinkSaves: [String: (String) -> Void] = [:]
    /// Initial markdown baselines for notes materialized from `NewNoteDraft` during this session.
    /// Cleared on first leave/close; if the note was emptied back to its initial state before leaving,
    /// `finalizeSessionDraftIfNeeded(at:)` deletes it so no empty file remains.
    private var sessionDraftInitialMarkdownByLowerPath: [String: String] = [:]
    private var indexPages = WorkspaceIndex.PageCache()
    private var cachedIndexTick = -1
    private var cachedIndexAssetTick = -1
    private var cachedIndexRosterSignature: WorkspaceMentions.RosterSignature?
    private var cachedIndexHiddenSignature: LayeredSettingsResolver.HiddenSettingsSignature?
    private var cachedIndex = WorkspaceIndex(entries: [], allTags: [], contactTags: [])
    private(set) var indexBuildCount = 0
    var indexPageBuildCount: Int { indexPages.pageBuildCount }

    private struct LinkMetadataCacheKey: Equatable {
        let linkMetadataTick: Int
        let directoryTopologyRevision: Int
        let assetRevisionTick: Int
        let showHiddenPaths: Bool
        let hiddenSignature: LayeredSettingsResolver.HiddenSettingsSignature
    }

    private struct DirectoryCardsCacheKey: Hashable {
        let documentLowerPath: String
        let includeHidden: Bool
        let sort: SortSpec?
    }

    private var linkMetadataCache = WorkspaceLinkMetadataIndex.Cache()
    private var cachedLinkMetadataKey: LinkMetadataCacheKey?
    private var cachedLinkMetadata = WorkspaceLinkMetadataIndex.empty
    private var cachedDirectoryCardsKey: LinkMetadataCacheKey?
    private var cachedDirectoryCards: [DirectoryCardsCacheKey: [WorkspaceEntrySummary]] = [:]
    private var cachedAllLogicalPathsTopologyRevision = -1
    private var cachedAllLogicalPaths: [String] = []
    private var checklistPreviewCache: [String: (source: String, preview: String?)] = [:]
    private struct ViewSidebarSummariesCacheKey: Equatable {
        let revisionTick: Int
        let pinnedViews: [WorkspaceView]
        let currentMemberID: UUID?
        let rosterSignature: WorkspaceMentions.RosterSignature
        let currentMemberNames: Set<String>
        let unseenPaths: Set<String>
        let todayStart: Date
        let showHiddenPaths: Bool
    }

    private var cachedSidebarTick = -1
    private var cachedSidebarTree: [WorkspaceSidebarNode] = []
    // (rootNoteIcon removed — top-level pages are peer forest roots)
    private var cachedPinnedEntriesTick = -1
    private var cachedPinnedEntriesPathsByLayout: [WorkspaceLayoutID: [String]] = [:]
    private var cachedPinnedEntriesByLayout: [WorkspaceLayoutID: [WorkspaceEntrySummary]] = [:]
    private var cachedActiveUnseenTick = -1
    private var cachedActiveUnseenSidebarTick = -1
    private var cachedActiveUnseenSource: Set<String> = []
    private var cachedActiveUnseenPaths: Set<String> = []
    private var sidebarSignatureByPath: [String: WorkspaceSidebarTree.SidebarSignature] = [:]
    private struct NoteSummaryCacheKey: Hashable {
        let path: String
        let revisionTick: Int
        let pending: Bool
        let blocked: Bool
        let showsApproval: Bool
    }
    private var noteSummaryCacheRevisionTick = -1
    private var noteSummaryCache: [NoteSummaryCacheKey: NoteSummary] = [:]
    private var parsedViewCacheRevisionTick = -1
    private var parsedViewCache: [String: WorkspaceView?] = [:]
    private var resolvedViewCache: [String: ViewResolution] = [:]
    private var resolvedPropertyRows: [String: [String: PropertyObservation]] = [:]
    private var unavailableCheckpointPropertyKeys: Set<String> = []
    private var unavailablePropertyKeys: Set<String> {
        unavailableCheckpointPropertyKeys.subtracting(
            pluginHost.computedPropertyDescriptors.map { PropertySchema.normalizeKey($0.key) }
        )
    }
    private var archiveAncestors: [String: String] = [:]
    private var activeFilePaths: Set<String> = []
    private var cachedViewSidebarSummariesKey: ViewSidebarSummariesCacheKey?
    private var cachedViewSidebarSummaries: [ViewSidebarSummary] = []
    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var reviewRoster: HouseholdRoster?
    private var reviewModifiedAtOverrides: [String: Date] = [:]
    private var reviewChangesOverrides: [String: [NoteChangeEntry]] = [:]
    #endif

    enum WorkspaceChangeEvent {
        case contentChanged
        case pathsMoved(storage: [String: String], logical: [CanonicalLogicalPath: CanonicalLogicalPath])
        case logicalPathsRemoved([CanonicalLogicalPath])
        case layoutDeleted(WorkspaceLayoutID)
    }

    var didSave: (() -> Void)?
    var viewedNoteForChanges: (() -> String?)?
    var didReloadFromRemote: (([String: String], [String: String], [PeerNoteChange]) -> Void)?
    var didUpdateGroupMetadata: ((UUID, String, Int) -> Void)?
    var didReconcileExternalEdit: (() -> Void)?
    private var changeObservers: [UUID: (WorkspaceChangeEvent) -> Void] = [:]

    @discardableResult
    func addChangeObserver(_ observer: @escaping (WorkspaceChangeEvent) -> Void) -> UUID {
        let id = UUID()
        changeObservers[id] = observer
        return id
    }

    func removeChangeObserver(_ id: UUID) {
        changeObservers.removeValue(forKey: id)
    }

    private func notifyChangeObservers(_ event: WorkspaceChangeEvent) {
        for observer in changeObservers.values {
            observer(event)
        }
    }

    init(
        rootDirectory: URL,
        folder: NotesFolder? = nil,
        localDirectoryMode: Bool = false,
        cacheNamespace: String? = nil,
        profileStore: UserProfileStore? = nil,
        beforeSave: ((String) throws -> Void)? = nil,
        preopenedNotes: LocalNotes? = nil
    ) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var directory = rootDirectory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        if let folder {
            try folder.validateAccessible()
        }
        let markdownFolderURL = folder?.url ?? directory.appendingPathComponent("notes", isDirectory: true)
        let resolvedProfileStore = profileStore ?? UserProfileStore(storageDirectory: directory)
        self.profileStore = resolvedProfileStore
        let resolvedSettingsStore = LocalSettingsStore(storageDirectory: resolvedProfileStore.storageDirectory)
        self.localSettingsStore = resolvedSettingsStore
        self.localSettings = resolvedSettingsStore.load()
        self.seenStore = SeenChangeStore(rootDirectory: directory)
        let resolvedRecentSearches = RecentSearchesStore(rootDirectory: directory)
        self.recentSearchesStore = resolvedRecentSearches
        self.recentSearches = resolvedRecentSearches.entries
        self.layoutStore = WorkspaceLayoutStore(rootDirectory: directory)
        self.folder = folder
        self.isLocalDirectory = localDirectoryMode
        self.markdownFolderURL = markdownFolderURL
        self.cacheNamespace = cacheNamespace
            ?? folder?.url.standardizedFileURL.path
            ?? directory.standardizedFileURL.path
        self.launcherHistory = LauncherHistoryStore(namespace: self.cacheNamespace)
        self.launcherPins = LauncherPinStore(namespace: self.cacheNamespace)
        if let preopenedNotes {
            self.notes = preopenedNotes
        } else if localDirectoryMode {
            self.notes = try LocalNotes.openWithLocalDirectory(
                statePath: directory.appendingPathComponent("workspace.sqlite").path,
                folderPath: markdownFolderURL.path
            )
        } else {
            self.notes = try LocalNotes.openWithFolder(
                statePath: directory.appendingPathComponent("workspace.sqlite").path,
                folderPath: markdownFolderURL.path
            )
        }
        self.beforeSave = beforeSave
        let migratedProfile = resolvedProfileStore.migrateLegacyDisplayNameIfNeeded(from: directory)
        self.displayName = migratedProfile.displayName
        self.avatarData = migratedProfile.avatarData
        try reload()
        self.pluginHost.attach(store: self)
        let watcher = FolderWatcher(rootURL: markdownFolderURL) { [weak self] in
            self?.scheduleReconcileFolder()
        }
        self.folderWatcher = watcher
        watcher.start()
    }

    deinit {
        reconcileTask?.cancel()
        pendingPinnedViewSummariesTask?.cancel()
        folderWatcher?.stop()
    }

    /// Opens SQLite and runs the initial folder reconciliation off the main actor, then
    /// constructs the `WorkspaceStore` on `@MainActor`.
    static func openAsync(
        rootDirectory: URL,
        folder: NotesFolder? = nil,
        localDirectoryMode: Bool = false,
        cacheNamespace: String? = nil,
        profileStore: UserProfileStore? = nil,
        beforeSave: ((String) throws -> Void)? = nil,
        priority: TaskPriority = .userInitiated
    ) async throws -> WorkspaceStore {
        try FileManager.default.createDirectory(
            at: rootDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        var directory = rootDirectory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        if let folder {
            try folder.validateAccessible()
        }
        let markdownFolderURL = folder?.url ?? directory.appendingPathComponent("notes", isDirectory: true)
        let statePath = directory.appendingPathComponent("workspace.sqlite").path
        let folderPath = markdownFolderURL.path

        let preopened = try await Task.detached(priority: priority) {
            if localDirectoryMode {
                return try LocalNotes.openWithLocalDirectory(statePath: statePath, folderPath: folderPath)
            }
            return try LocalNotes.openWithFolder(statePath: statePath, folderPath: folderPath)
        }.value

        return try WorkspaceStore(
            rootDirectory: rootDirectory,
            folder: folder,
            localDirectoryMode: localDirectoryMode,
            cacheNamespace: cacheNamespace,
            profileStore: profileStore,
            beforeSave: beforeSave,
            preopenedNotes: preopened
        )
    }

    /// Warms derived in-memory caches (`index`, `sidebarTree`) so switching to this
    /// workspace renders its sidebar and quick-open state without first-frame stalls.
    func prewarmDerivedCaches() {
        _ = index
        _ = sidebarTree
    }

    // MARK: - Layered Appearance Settings

    var settingsGroupKey: String {
        groupID?.uuidString ?? LocalSettingsDocument.localGroupKey
    }

    var appFontSetting: FontSetting {
        localSettings.app.appearanceFont ?? .default
    }

    var appHeadingFontSetting: HeadingFontSetting {
        localSettings.app.appearanceHeadingFont ?? .sameAsBody
    }

    var appFontSizeSetting: FontSizeSetting {
        localSettings.app.appearanceFontSize ?? .default
    }

    var appAppearanceSettings: AppearanceSettings {
        AppearanceSettings(
            bodyFont: appFontSetting,
            headingFont: appHeadingFontSetting,
            fontSize: appFontSizeSetting
        )
    }

    private var cachedPathCatalogPaths: [String]?
    private var cachedPathCatalogAssetTick = -1
    private var cachedPathCatalog: LogicalPathCatalog?
    private var cachedAppearanceSettingsKey: AppearanceCacheKey?
    private var cachedAppearanceByScope: [String: ResolvedAppearance] = [:]

    private struct AppearanceCacheKey: Equatable {
        let groupKey: String
        let local: LocalSettingsDocument
        let shared: [String: SettingsNode]
    }

    /// Cached `LogicalPathCatalog` invalidated only when the set of storage or asset paths changes,
    /// avoiding full `WorkspaceIndex` rebuilds (and Rust `LogicalPathResolver` FFI) on body edits.
    var pathCatalog: LogicalPathCatalog {
        if let cached = cachedPathCatalog,
           cachedPathCatalogPaths == paths,
           cachedPathCatalogAssetTick == assetRevisionTick {
            return cached
        }
        let assetPaths = assetMetasByLowerPath.values.map(\.path).sorted()
        let catalog = LogicalPathCatalog(storagePaths: paths, assetPaths: assetPaths)
        cachedPathCatalogPaths = paths
        cachedPathCatalogAssetTick = assetRevisionTick
        cachedPathCatalog = catalog
        return catalog
    }

    func resolvedAppearance(forNotePath notePath: String?) -> ResolvedAppearance {
        let scope = notePath.map { LayeredSettingsResolver.scopePath(forNotePath: $0, in: pathCatalog) } ?? "/"
        return resolvedAppearance(forScopePath: scope)
    }

    func resolvedAppearance(forScopePath scopePath: String) -> ResolvedAppearance {
        let key = AppearanceCacheKey(
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings
        )
        if cachedAppearanceSettingsKey != key {
            cachedAppearanceSettingsKey = key
            cachedAppearanceByScope.removeAll(keepingCapacity: true)
        }
        if let cached = cachedAppearanceByScope[scopePath] {
            return cached
        }
        let resolved = LayeredSettingsResolver.resolveAppearance(
            groupKey: key.groupKey,
            path: scopePath,
            local: key.local,
            shared: key.shared
        )
        cachedAppearanceByScope[scopePath] = resolved
        return resolved
    }

    func resolvedFont(forNotePath notePath: String?) -> ResolvedFont {
        let scope = notePath.map { LayeredSettingsResolver.scopePath(forNotePath: $0, in: pathCatalog) } ?? "/"
        return resolvedFont(forScopePath: scope)
    }

    func resolvedFont(forScopePath scopePath: String) -> ResolvedFont {
        LayeredSettingsResolver.resolveFont(
            groupKey: settingsGroupKey,
            path: scopePath,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    func setAppFont(_ font: FontSetting) throws {
        var next = localSettings
        LayeredSettingsResolver.setAppFont(font, in: &next)
        try localSettingsStore.save(next)
        localSettings = next
    }

    func setAppHeadingFont(_ font: HeadingFontSetting) throws {
        var next = localSettings
        LayeredSettingsResolver.setAppHeadingFont(font, in: &next)
        try localSettingsStore.save(next)
        localSettings = next
    }

    func setAppFontSize(_ size: FontSizeSetting) throws {
        var next = localSettings
        LayeredSettingsResolver.setAppFontSize(size, in: &next)
        try localSettingsStore.save(next)
        localSettings = next
    }

    func setPersonalPathFont(_ font: FontSetting, forScopePath scopePath: String) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathFont(
            font,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
    }

    func setPersonalPathHeadingFont(_ font: HeadingFontSetting, forScopePath scopePath: String) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathHeadingFont(
            font,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
    }

    func setPersonalPathFontSize(_ size: FontSizeSetting, forScopePath scopePath: String) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathFontSize(
            size,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
    }

    // MARK: - Hidden Paths

    var folderSortAndCollapseSignature: LayeredSettingsResolver.FolderSortAndCollapseSignature {
        LayeredSettingsResolver.FolderSortAndCollapseSignature(
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    private var cachedHiddenSettingsSignature: LayeredSettingsResolver.HiddenSettingsSignature?

    var hiddenSettingsSignature: LayeredSettingsResolver.HiddenSettingsSignature {
        if let cachedHiddenSettingsSignature {
            return cachedHiddenSettingsSignature
        }
        let signature = LayeredSettingsResolver.HiddenSettingsSignature(
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings
        )
        cachedHiddenSettingsSignature = signature
        return signature
    }

    var hasAnyHiddenPaths: Bool {
        hiddenSettingsSignature.hasAnyHiddenPath
    }

    var explicitHiddenPathOverrides: [LayeredSettingsResolver.HiddenPathOverride] {
        LayeredSettingsResolver.explicitHiddenPathOverrides(
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    func resolvedHidden(forScopePath scopePath: String) -> ResolvedSetting<Bool> {
        LayeredSettingsResolver.resolveHidden(
            groupKey: settingsGroupKey,
            path: scopePath,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    func isHidden(scopePath: String) -> Bool {
        hiddenSettingsSignature.isHidden(scopePath: scopePath)
    }

    func isHidden(in scope: CanonicalLogicalPath) -> Bool {
        isHidden(scopePath: pathCatalog.casedScope(for: scope))
    }

    func isHidden(notePath: String) -> Bool {
        if let entry = linkMetadataEntry(forPath: notePath) {
            return entry.isHidden
        }
        let scope = LayeredSettingsResolver.scopePath(forNotePath: notePath, in: pathCatalog)
        return isHidden(scopePath: scope)
    }

    func setPersonalPathHidden(_ hidden: Bool, forScopePath scopePath: String) throws {
        let previousSig = hiddenSettingsSignature
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathHidden(
            hidden,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
        if hiddenSettingsSignature != previousSig {
            sidebarRevisionTick += 1
            todosRevisionTick += 1
            viewsDefinitionRevisionTick += 1
            directoryTopologyRevision += 1
            linkMetadataTick += 1
            pinnedViewSummariesTick += 1
            bumpRevisionTick(notifyUI: true)
            notifyMetadataIndexChanged()
        }
    }

    func toggleShowHiddenPaths() {
        showHiddenPaths.toggle()
    }

    var queryPropertyRows: QueryPropertyRows {
        QueryPropertyRows(rows: resolvedPropertyRows, liveValues: liveQueryPropertiesByPath)
    }

    // MARK: - Folder Sort & Archived Visibility

    var currentItemSortContext: ItemSortContext {
        ItemSortContext(presenceByPath: presenceByPath, roster: roster, propertyRows: queryPropertyRows)
    }

    var availableCustomSortOptions: [CustomSortKeyOption] {
        CustomSortKeyOption.availableOptions(index: index, pluginHost: pluginHost)
    }

    func folderSort(forScopePath scopePath: String) -> SortSpec {
        LayeredSettingsResolver.resolveFolderSort(
            groupKey: settingsGroupKey,
            path: scopePath,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    func folderSort(forNotePath notePath: String) -> SortSpec {
        let scope = LayeredSettingsResolver.scopePath(forNotePath: notePath, in: pathCatalog)
        return folderSort(forScopePath: scope)
    }

    func setPersonalPathFolderSort(_ sort: SortSpec, forScopePath scopePath: String) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathFolderSort(
            sort,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
        quickActionsRevisionTick += 1
        sidebarRevisionTick += 1
        directoryTopologyRevision += 1
        linkMetadataTick += 1
        notifyMetadataIndexChanged()
    }

    func folderCollapseWindow(forScopePath scopePath: String) -> FolderCollapseWindow {
        LayeredSettingsResolver.resolveFolderCollapseWindow(
            groupKey: settingsGroupKey,
            path: scopePath,
            local: localSettings,
            shared: sharedPathSettings
        )
    }

    func folderCollapseWindow(forNotePath notePath: String) -> FolderCollapseWindow {
        let scope = LayeredSettingsResolver.scopePath(forNotePath: notePath, in: pathCatalog)
        return folderCollapseWindow(forScopePath: scope)
    }

    func setPersonalPathFolderCollapseWindow(_ window: FolderCollapseWindow, forScopePath scopePath: String) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathFolderCollapseWindow(
            window,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next,
            shared: sharedPathSettings
        )
        try localSettingsStore.save(next)
        localSettings = next
        quickActionsRevisionTick += 1
        sidebarRevisionTick += 1
        directoryTopologyRevision += 1
        linkMetadataTick += 1
        notifyMetadataIndexChanged()
    }

    /// Returns `true` when `entry` itself or any visible descendant under its companion directory
    /// is currently open, recently opened, unread, or modified at/after `recentCutoff`.
    /// Keeps folder link lists and the passive unlinked-children footer in sync with `WorkspaceSidebarTree`.
    func entryOrDescendantIsActive(
        _ entry: WorkspaceEntrySummary,
        recentCutoff: Date,
        activeLowerPath: String?,
        recentOpens: [String: Date],
        unseenLower: Set<String>
    ) -> Bool {
        let lowerPath = entry.path.lowercased()
        if activeLowerPath == lowerPath
            || (recentOpens[lowerPath].map { $0 >= recentCutoff } ?? false)
            || unseenLower.contains(lowerPath)
            || entry.updatedAt >= recentCutoff {
            return true
        }
        let dir = pathCatalog.companionDirectory(forStorage: entry.path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !dir.isEmpty else { return false }
        let prefix = "/\(dir.lowercased())/"
        for candidate in linkMetadata.entries {
            guard !candidate.isArchived, (showHiddenPaths || !candidate.isHidden), !candidate.isContact else { continue }
            let candidateLogical = pathCatalog.logicalPath(forStorage: candidate.path).lowercased()
            guard candidateLogical.hasPrefix(prefix) else { continue }
            let candidateLower = candidate.path.lowercased()
            if activeLowerPath == candidateLower
                || (recentOpens[candidateLower].map { $0 >= recentCutoff } ?? false)
                || unseenLower.contains(candidateLower)
                || candidate.updatedAt >= recentCutoff {
                return true
            }
        }
        return false
    }

    // MARK: - Path Quick Actions

    func resolvedQuickActions(
        forNotePath notePath: String?,
        surface: QuickActionSurface
    ) -> [ResolvedPathQuickAction] {
        let scope = notePath.map { pathCatalog.canonicalLogicalPath(forStorage: $0) } ?? .root
        return resolvedQuickActions(in: scope, surface: surface)
    }

    private struct QuickActionsCacheKey: Hashable {
        let scope: CanonicalLogicalPath
        let surface: QuickActionSurface
    }
    private var cachedQuickActionTopology = -1
    private var cachedResolvedQuickActions: [QuickActionsCacheKey: [ResolvedPathQuickAction]] = [:]

    func resolvedQuickActions(
        in scope: CanonicalLogicalPath,
        surface: QuickActionSurface
    ) -> [ResolvedPathQuickAction] {
        if cachedQuickActionTopology != directoryTopologyRevision {
            cachedResolvedQuickActions.removeAll()
            cachedQuickActionTopology = directoryTopologyRevision
        }
        let key = QuickActionsCacheKey(scope: scope, surface: surface)
        if let cached = cachedResolvedQuickActions[key] {
            return cached
        }
        let resolved = PathQuickActionResolver.resolveActions(
            in: scope,
            surface: surface,
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings,
            catalog: pathCatalog
        )
        cachedResolvedQuickActions[key] = resolved
        return resolved
    }

    func definedQuickActions(
        forScopePath scopePath: String,
        scope: SettingsWriteScope
    ) -> [PathQuickAction] {
        switch scope {
        case .everyoneInGroup:
            return LayeredSettingsResolver.explicitSharedQuickActions(
                at: scopePath,
                in: sharedPathSettings
            )
        case .onlyForMe:
            return LayeredSettingsResolver.explicitPersonalQuickActions(
                groupKey: settingsGroupKey,
                at: scopePath,
                in: localSettings
            )
        }
    }

    func combinedDefinedQuickActionsCount(forScopePath scopePath: String) -> Int {
        PathQuickActionResolver.combinedActionsDefined(
            at: CanonicalLogicalPath(scopePath),
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings
        ).count
    }

    func inheritedQuickActions(forScopePath scopePath: String) -> [ResolvedPathQuickAction] {
        PathQuickActionResolver.resolveInheritedActions(
            in: CanonicalLogicalPath(scopePath),
            groupKey: settingsGroupKey,
            local: localSettings,
            shared: sharedPathSettings,
            catalog: pathCatalog
        )
    }

    func setPersonalPathQuickActions(
        _ actions: [PathQuickAction],
        forScopePath scopePath: String
    ) throws {
        var next = localSettings
        LayeredSettingsResolver.setPersonalPathQuickActions(
            actions,
            groupKey: settingsGroupKey,
            path: scopePath,
            local: &next
        )
        try localSettingsStore.save(next)
        localSettings = next
        quickActionsRevisionTick += 1
    }

    /// Template notes available for discovery in the active workspace.
    var allTemplates: [TemplateSummary] {
        index.entries.compactMap { entry in
            guard entry.isTemplate, isTemplateVisible(entry) else { return nil }
            return templateSummary(for: entry)
        }
    }

    private func templateSummary(for entry: WorkspaceEntrySummary) -> TemplateSummary {
        let displayPath = pathCatalog.logicalPath(forStorage: entry.path)
        return TemplateSummary(
            logicalPath: pathCatalog.canonicalLogicalPath(forStorage: entry.path),
            displayPath: displayPath,
            title: entry.title
        )
    }

    func referencedTemplate(at path: CanonicalLogicalPath) -> TemplateSummary? {
        guard let template = loadTemplate(at: path, explicitReference: true) else { return nil }
        return templateSummary(for: template.entry)
    }

    func prepareNewTemplateDraft(
        scope: CanonicalLogicalPath? = nil,
        inDirectory directory: String
    ) throws -> NewNoteDraft {
        guard scope.map({ pathCatalog.hasExistingScope($0) }) != false,
              let destination = scope.map({ pathCatalog.storageDirectory(for: $0) }) ?? directory else {
            throw WorkspaceError.Save
        }
        let body = setLeadingMarkdownH1(markdown: "", title: "", replaceExisting: true)
        let initial = try NoteDocument(body).settingType(NoteDocument.DocumentKind.template.rawValue)
        return NewNoteDraft(
            directory: destination,
            explicitPath: nil,
            fallbackSlug: "template",
            initialMarkdown: initial,
            displayTitle: "New Template"
        )
    }

    private func isTemplateVisible(_ entry: WorkspaceEntrySummary, explicitReference: Bool = false) -> Bool {
        !entry.isArchived && (explicitReference || showHiddenPaths || !entry.isHidden)
    }

    private func loadTemplate(
        at path: CanonicalLogicalPath,
        explicitReference: Bool = false
    ) -> (entry: WorkspaceEntrySummary, snapshot: TemplateSnapshot)? {
        guard let storagePath = pathCatalog.resolveStoragePath(for: path),
              let entry = index.entry(forPath: storagePath),
              isTemplateVisible(entry, explicitReference: explicitReference),
              let snapshot = TemplateSnapshot(NoteDocument(text(for: storagePath))) else { return nil }
        return (entry, snapshot)
    }

    /// Resolves a standalone `type: template` launch inside `targetDirectory`.
    func resolveTemplateLaunch(
        templateLogicalPath: CanonicalLogicalPath,
        scope: CanonicalLogicalPath? = nil,
        targetDirectory: String,
        titleOverride: String? = nil
    ) -> TemplateLaunchRequest? {
        guard scope.map({ pathCatalog.hasExistingScope($0) }) != false,
              let template = loadTemplate(at: templateLogicalPath),
              let destination = scope.map({ pathCatalog.storageDirectory(for: $0) }) ?? targetDirectory else { return nil }
        return TemplateLaunchRequest(
            displayName: template.entry.title,
            workspaceSession: templateWorkspaceSession,
            template: template.snapshot,
            targetDirectory: destination,
            anchorScopePath: scope ?? pathCatalog.scope(forStorageDirectory: targetDirectory),
            titleOverride: titleOverride
        )
    }

    /// Resolves a Path Quick Action launch (with optional backing `type: template` note).
    func resolveQuickActionLaunch(
        _ resolved: ResolvedPathQuickAction,
        initialTitle: String? = nil
    ) -> TemplateLaunchRequest? {
        let snapshot: TemplateSnapshot?
        if let path = resolved.action.templatePath {
            guard let template = loadTemplate(at: path, explicitReference: true) else { return nil }
            snapshot = template.snapshot
        } else {
            snapshot = nil
        }
        return TemplateLaunchRequest(
            displayName: resolved.action.name,
            workspaceSession: templateWorkspaceSession,
            template: snapshot,
            targetDirectory: resolved.targetDirectory,
            anchorScopePath: resolved.anchorScopePath,
            titleOverride: initialTitle,
            overrides: resolved.action.templateOverrides
        )
    }

    private func makeTemplateRenderContext(
        anchorScopePath: CanonicalLogicalPath,
        variableValues: [String: String] = [:],
        now: Date = Date()
    ) -> TemplateRenderContext {
        let anchor = pathCatalog.scopeLocation(anchorScopePath)
        let anchorSlug = anchor?.leaf ?? ""
        let ownerMarkdown = anchor?.ownerStoragePath.map { text(for: $0) }
        let anchorDisplayName = templateAnchorTitle(leaf: anchorSlug, ownerMarkdown: ownerMarkdown, workspaceName: groupName)

        return TemplateRenderContext(
            anchorDisplayName: anchorDisplayName,
            anchorSlug: anchorSlug,
            currentUserDisplayName: displayName,
            currentMemberReference: currentMemberReference,
            propertyRegistry: propertyRegistry,
            roster: roster,
            now: now,
            variables: variableValues
        )
    }

    /// Expands built-in placeholders inside declared variable defaults for prompt prefill.
    func defaultVariableValues(for request: TemplateLaunchRequest, now: Date = Date()) -> [String: String] {
        guard request.workspaceSession == templateWorkspaceSession,
              !request.variables.isEmpty else { return [:] }
        let context = makeTemplateRenderContext(anchorScopePath: request.anchorScopePath, now: now)
        var defaults: [String: String] = [:]
        defaults.reserveCapacity(request.variables.count)
        for variable in request.variables {
            if let rawDefault = variable.defaultValue {
                defaults[variable.name] = TemplateRenderer.substitutePlaceholders(rawDefault, context: context)
            } else {
                defaults[variable.name] = ""
            }
        }
        return defaults
    }

    /// Unified draft preparation for both standalone `type: template` launches and Path Quick Actions.
    func prepareDraft(
        for request: TemplateLaunchRequest,
        variableValues: [String: String] = [:],
        now: Date = Date()
    ) -> NewNoteDraft? {
        guard request.workspaceSession == templateWorkspaceSession,
              request.variables.allSatisfy({ variableValues[$0.name] != nil }) else { return nil }
        let context = makeTemplateRenderContext(
            anchorScopePath: request.anchorScopePath,
            variableValues: variableValues,
            now: now
        )
        let rendered = TemplateRenderer.render(
            template: request.template,
            overrides: request.overrides,
            fallbackName: request.displayName,
            context: context,
            titleOverride: request.titleOverride
        )
        let displayName = request.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = rendered.title.isEmpty ? (displayName.isEmpty ? "New Note" : displayName) : rendered.title
        return NewNoteDraft(
            directory: request.targetDirectory,
            explicitPath: nil,
            fallbackSlug: rendered.suggestedSlug,
            initialMarkdown: rendered.markdown,
            displayTitle: displayTitle
        )
    }

    func prepareNewNoteDraft(atPath rawPath: String) -> NewNoteDraft? {
        guard let normalized = WorkspacePath.normalize(rawPath) else { return nil }
        let directory = WorkspacePath.parentDirectory(of: normalized)
        let title = QuickOpenPathFormatting.initialTitle(forNotePath: normalized)
        let initialBody = title.isEmpty ? "" : setLeadingMarkdownH1(markdown: "", title: title, replaceExisting: true)
        let baseSlug = WorkspacePath.slugify(title.isEmpty ? WorkspacePath.displayName(for: normalized) : title)
        return NewNoteDraft(
            directory: directory,
            explicitPath: normalized,
            fallbackSlug: baseSlug.isEmpty ? "note" : baseSlug,
            initialMarkdown: initialBody,
            displayTitle: title.isEmpty ? "New Note" : title
        )
    }

    /// Strictly logical-path target resolution used by command dispatch, navigation, and plugins.
    func resolveTarget(forLogicalPath rawLogicalPath: String) -> WorkspaceResolvedTarget {
        let trimmed = rawLogicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalidPath(detail: "Path cannot be empty.")
        }
        if trimmed.allSatisfy({ $0 == "/" }) {
            return .root
        }
        let inner = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let canonicalLogical = "/\(inner)"

        if let storagePath = pathCatalog.resolveStoragePath(forLogical: canonicalLogical) {
            let archived = linkMetadataEntry(forPath: storagePath)?.isArchived ?? false
            return .note(storagePath: storagePath, isArchived: archived)
        }

        if pluginHost.hasVirtualPath(canonicalLogical) {
            let segments = inner.split(separator: "/", omittingEmptySubsequences: false)
            let isValidVirtual = !segments.isEmpty && segments.allSatisfy { seg in
                !seg.isEmpty && seg != "." && seg != ".."
            }
            if !isValidVirtual {
                return .invalidPath(detail: "Invalid logical path '\(rawLogicalPath)'.")
            }
            return .virtualPlugin(logicalPath: canonicalLogical)
        }

        let writeResolution = pathCatalog.resolveForWrite(logicalPath: canonicalLogical)
        let prefix = inner.lowercased() + "/"
        let hasActiveChild = linkMetadata.entries.contains {
            !$0.isArchived && $0.path.lowercased().hasPrefix(prefix)
        }

        switch writeResolution {
        case .existing(let storagePath):
            let archived = linkMetadataEntry(forPath: storagePath)?.isArchived ?? false
            return .note(storagePath: storagePath, isArchived: archived)
        case .create(let storagePath):
            if hasActiveChild {
                return .folder(directoryPath: inner, creatableStoragePath: storagePath)
            }
            return .missing(creatableStoragePath: storagePath)
        case .storageCollision(let occupiedStoragePath, let ownerLogicalPath, _):
            return .storageCollision(
                occupiedStoragePath: occupiedStoragePath,
                ownerLogicalPath: ownerLogicalPath
            )
        case .invalidPath(let detail):
            if hasActiveChild {
                return .folder(directoryPath: inner, creatableStoragePath: nil)
            }
            return .invalidPath(detail: detail)
        }
    }

    /// Resolves any opaque logical (or storage) deep-link path into an openable selection.
    /// If nothing exists at that path yet, returns an unpersisted empty `NewNoteDraft`
    /// bound to the canonical creation path, materialized only when the user writes to it.
    func resolveSelection(forDeepLinkPath rawPath: String, existingOnly: Bool = false) -> WorkspaceSidebarSelection? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.allSatisfy({ $0 == "/" }) {
            return startPageSelection()
        }

        if !trimmed.hasPrefix("/") {
            if let existing = paths.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return existingOnly && linkMetadataEntry(forPath: existing)?.isArchived == true ? nil : .note(path: existing)
            }
        }

        let resolvedTarget = resolveTarget(forLogicalPath: trimmed)
        switch resolvedTarget {
        case .root:
            return startPageSelection()
        case .virtualPlugin(let logicalPath):
            return .note(path: logicalPath)
        case .note(let storagePath, let isArchived):
            return existingOnly && isArchived ? nil : .note(path: storagePath)
        case .storageCollision(let occupiedStoragePath, _):
            return existingOnly ? nil : .note(path: occupiedStoragePath)
        case .folder(_, let creatableStoragePath):
            if !existingOnly, !trimmed.hasPrefix("/"), let normalizedStorage = WorkspacePath.normalize(trimmed) {
                return makeEmptyDeepLinkDraft(forStoragePath: normalizedStorage)
            }
            guard !existingOnly, let targetStoragePath = creatableStoragePath else { return nil }
            return makeEmptyDeepLinkDraft(forStoragePath: targetStoragePath)
        case .missing(let creatableStoragePath):
            if !existingOnly, !trimmed.hasPrefix("/"), let normalizedStorage = WorkspacePath.normalize(trimmed) {
                return makeEmptyDeepLinkDraft(forStoragePath: normalizedStorage)
            }
            return existingOnly ? nil : makeEmptyDeepLinkDraft(forStoragePath: creatableStoragePath)
        case .invalidPath:
            if !existingOnly, !trimmed.hasPrefix("/"), let normalizedStorage = WorkspacePath.normalize(trimmed) {
                return makeEmptyDeepLinkDraft(forStoragePath: normalizedStorage)
            }
            return nil
        }
    }

    private func makeEmptyDeepLinkDraft(forStoragePath targetStoragePath: String) -> WorkspaceSidebarSelection {
        if let existing = paths.first(where: { $0.caseInsensitiveCompare(targetStoragePath) == .orderedSame }) {
            return .note(path: existing)
        }
        let directory = WorkspacePath.parentDirectory(of: targetStoragePath)
        let displayName = WorkspacePath.displayName(for: targetStoragePath)
        let slug = WorkspacePath.slugify(displayName)
        let draft = NewNoteDraft(
            directory: directory,
            explicitPath: targetStoragePath,
            fallbackSlug: slug.isEmpty ? "note" : slug,
            initialMarkdown: "",
            displayTitle: displayName.isEmpty ? "New Note" : displayName
        )
        return .newDraft(draft)
    }

    @discardableResult
    func commitNewNoteDraft(_ draft: NewNoteDraft, markdown rawMarkdown: String) throws -> String {
        let working = rawMarkdown

        let slug = editedDraftSlug(
            explicitPath: draft.explicitPath != nil, initialMarkdown: draft.initialMarkdown,
            currentMarkdown: working, fallbackSlug: draft.fallbackSlug
        )

        try beforeSave?(working)
        let created = try notes.createDraftNote(
            directory: draft.directory, explicitPath: draft.explicitPath, slug: slug, markdown: working
        )
        let candidate = created.path
        folderWatcher?.recordLocalWrite(relativePath: candidate, expectedByteCount: working.utf8.count)
        let savedText = resolvedSavedText(for: candidate, fallback: working)
        didWrite(recordAndMergeBacklinks(primary: [candidate: savedText], backlinks: created.updatedBacklinks))
        sessionDraftInitialMarkdownByLowerPath[candidate.lowercased()] = draft.initialMarkdown
        return candidate
    }

    /// Finalizes a note that was materialized from a `NewNoteDraft` in the current editing session.
    /// If the user emptied it back to its initial draft state before closing/leaving, removes it so
    /// no empty file remains; otherwise stops tracking it so later edits treat it as a normal note.
    @discardableResult
    func finalizeSessionDraftIfNeeded(at rawPath: String) -> Bool {
        let key = rawPath.lowercased()
        guard let initialMarkdown = sessionDraftInitialMarkdownByLowerPath.removeValue(forKey: key) else {
            return false
        }
        guard let resolved = notePath(rawPath),
              exists(resolved),
              !didFailSave(resolved) else {
            return false
        }
        let currentMarkdown = text(for: resolved)
        guard !NewNoteDraft.shouldCommit(initialMarkdown: initialMarkdown, currentMarkdown: currentMarkdown) else {
            return false
        }
        do {
            try softDelete(resolved)
            return true
        } catch {
            return false
        }
    }

    func prunePersonalSettings(forGroupID removedGroupID: UUID) {
        var next = localSettingsStore.load()
        guard next.pruneGroup(removedGroupID) else { return }
        try? localSettingsStore.save(next)
        localSettings = next
    }

    private struct ReloadSnapshot: Sendable {
        let saved: [PeerNote]
        let viewedChanges: (String, [PeerNoteChange])?
        let visibility: PeerFileVisibility
        let unavailablePropertyKeys: Set<String>
        let remoteRoster: HouseholdRoster?
        let remoteGroupID: UUID?
        let groupName: String?
        let hiddenProperties: [String]
        let decodedPathSettings: [String: SettingsNode]
        let personLayouts: [WorkspaceLayoutDefinition]
        let startPageLogicalPath: String
        let resolvedStartPageStoragePath: String?
        let folderTitleRules: [String: [String]]
        let propertyRegistry: PropertyRegistry
        let peerAssets: [PeerAssetMeta]?
        let folderIcons: [String: String]
        let syncSnapshot: PeerSyncSnapshot
    }

    private nonisolated static func fetchReloadSnapshot(notes: LocalNotes, viewed: (path: String, markdown: String)?) throws -> ReloadSnapshot {
        let workspace = try notes.localEditorSnapshot()
        let remoteRoster = workspace.roster.map { replica in
            HouseholdRoster(currentMemberID: replica.currentMemberId.flatMap(PropertySchema.memberID),
                            members: replica.members.compactMap { person in
                guard let id = PropertySchema.memberID(person.id) else { return nil }
                return HouseholdMember(
                    id: id,
                    name: person.name,
                    detail: person.detail,
                    active: person.active,
                    hidden: person.hidden,
                    avatarData: person.avatar,
                    endpoints: person.endpoints
                )
            })
        }
        let remoteGroupID = try notes.groupId().flatMap(UUID.init(uuidString:))
        let name = try notes.groupName()
        let hiddenProperties = (try? notes.autoHideProperties()) ?? Self.defaultAutoHidePropertyKeys
        let rawPathSettings = (try? notes.pathSettings()) ?? [:]
        var decodedPathSettings: [String: SettingsNode] = [:]
        for (path, json) in rawPathSettings {
            if let node = SettingsNode.fromJSON(json), !node.isEmpty {
                decodedPathSettings[path] = node
            }
        }
        let rawLayouts = (try? notes.personLayouts()) ?? []
        let mappedLayouts: [WorkspaceLayoutDefinition] = {
            let converted = rawLayouts.map { rec in
                WorkspaceLayoutDefinition(
                    id: WorkspaceLayoutID(rawValue: rec.id),
                    order: rec.order,
                    name: rec.name,
                    icon: rec.icon,
                    rootPaths: rec.rootPaths,
                    pinnedPaths: rec.pinnedPaths
                )
            }
            if converted.contains(where: { $0.id.isDefault }) {
                return converted
            }
            return [.makeDefault()] + converted
        }()
        let startPageLogicalPath = (try? notes.startPage()) ?? ""
        let resolvedStartPageStoragePath = (try? notes.resolvedStartPagePath()) ?? nil
        let decodedPropertyRegistry = PropertyRegistry(wireMap: workspace.propertyTypes)
        let peerAssets = try? notes.listAssets()
        let folderIcons = (try? notes.folderIconAssets()) ?? [:]
        let syncSnapshot = notes.syncSnapshot()
        let changes: [PeerNoteChange]
        if let viewed, let current = workspace.notes.first(where: { $0.path == viewed.path }),
           current.markdown != viewed.markdown {
            changes = (try? notes.noteChanges(path: viewed.path)) ?? []
        } else {
            changes = []
        }
        return ReloadSnapshot(
            saved: workspace.notes,
            viewedChanges: viewed.map { ($0.path, changes) },
            visibility: workspace.visibility,
            unavailablePropertyKeys: Set(workspace.unavailablePropertyKeys),
            remoteRoster: remoteRoster,
            remoteGroupID: remoteGroupID,
            groupName: name,
            hiddenProperties: hiddenProperties,
            decodedPathSettings: decodedPathSettings,
            personLayouts: mappedLayouts,
            startPageLogicalPath: startPageLogicalPath,
            resolvedStartPageStoragePath: resolvedStartPageStoragePath,
            folderTitleRules: folderTitlePropertyRules(settings: rawPathSettings),
            propertyRegistry: decodedPropertyRegistry,
            peerAssets: peerAssets,
            folderIcons: folderIcons,
            syncSnapshot: syncSnapshot
        )
    }

    private var viewedRevision: (path: String, markdown: String)? {
        guard let path = viewedNoteForChanges?(), let body = markdown[path] else { return nil }
        return (path, body)
    }

    func reload() throws {
        let snapshot = try Self.fetchReloadSnapshot(notes: notes, viewed: viewedRevision)
        applyReloadSnapshot(snapshot)
        pluginHost.refreshFromStore()
    }

    private var localWriteGeneration: UInt64 = 0

    /// Runs all Rust/SQLite FFI reads for a workspace reload off `@MainActor`, then applies
    /// the resulting snapshot on `@MainActor`. Retries if a local `@MainActor` write occurred
    /// while the background fetch was in flight so fresh user edits are never clobbered.
    func reloadAsync() async throws {
        let localNotes = notes
        while !Task.isCancelled {
            let startGen = localWriteGeneration
            let viewed = viewedRevision
            let snapshot = try await Task.detached(priority: .utility) {
                try Self.fetchReloadSnapshot(notes: localNotes, viewed: viewed)
            }.value
            guard !Task.isCancelled else { return }
            if localWriteGeneration == startGen {
                applyReloadSnapshot(snapshot)
                pluginHost.refreshFromStore()
                return
            }
        }
    }

    /// Lightweight coverage-only refresh used when a peer acknowledges our edits without
    /// delivering new content. Avoids `reconcileFolder()`, `notes()`, and `assets()`.
    func refreshPendingPathsAsync() async {
        let localNotes = notes
        let startGen = localWriteGeneration
        guard let pendingList = try? await Task.detached(priority: .utility, operation: {
            try localNotes.pendingNotePaths()
        }).value else {
            return
        }
        guard !Task.isCancelled, localWriteGeneration == startGen else { return }
        let pending = Set(pendingList)
        if pendingPaths != pending {
            pendingPaths = pending
        }
    }

    private func applyReloadSnapshot(_ snapshot: ReloadSnapshot) {
        let saved = snapshot.saved
        let propertyRows = Dictionary(saved.map { ($0.path, $0.resolvedProperties) }, uniquingKeysWith: { first, _ in first })
        let nextActivePaths = Set(snapshot.visibility.activePaths)
        let archiveScopeChanged = archiveAncestors != snapshot.visibility.archiveAncestors || activeFilePaths != nextActivePaths
        archiveAncestors = snapshot.visibility.archiveAncestors
        activeFilePaths = nextActivePaths
        let resolvedPropertiesChanged = resolvedPropertyRows != propertyRows || unavailableCheckpointPropertyKeys != snapshot.unavailablePropertyKeys
        resolvedPropertyRows = propertyRows
        unavailableCheckpointPropertyKeys = snapshot.unavailablePropertyKeys
        let previous = markdown
        let files = Dictionary(saved.map { ($0.path, $0.markdown) }, uniquingKeysWith: { first, _ in first })
        editorSnapshots = Dictionary(saved.map { note in
            (note.path, PeerNoteEditSnapshot(base: note.editBase, markdown: note.markdown))
        }, uniquingKeysWith: { first, _ in first })
        var dates: [String: Date] = [:]
        var createdDates: [String: Date] = [:]
        var loroFieldsByPath: [String: [PathMetadataField]] = [:]
        for note in saved {
            let resolvedCreatedAt: Date?
            if note.createdAtMs > 0 {
                let d = Date(timeIntervalSince1970: TimeInterval(note.createdAtMs) / 1000.0)
                createdDates[note.path] = d
                resolvedCreatedAt = d
            } else if let existing = createdAtByPath[note.path] {
                createdDates[note.path] = existing
                resolvedCreatedAt = existing
            } else {
                resolvedCreatedAt = nil
            }
            let resolvedUpdatedAt: Date
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if let overrideDate = reviewModifiedAtOverrides[note.path] {
                dates[note.path] = overrideDate
                resolvedUpdatedAt = overrideDate
            } else if note.updatedAtMs > 0 {
                let d = Date(timeIntervalSince1970: TimeInterval(note.updatedAtMs) / 1000.0)
                dates[note.path] = d
                resolvedUpdatedAt = d
            } else {
                let d = modifiedAtByPath[note.path] ?? .distantPast
                dates[note.path] = d
                resolvedUpdatedAt = d
            }
            #else
            if note.updatedAtMs > 0 {
                let d = Date(timeIntervalSince1970: TimeInterval(note.updatedAtMs) / 1000.0)
                dates[note.path] = d
                resolvedUpdatedAt = d
            } else {
                let d = modifiedAtByPath[note.path] ?? .distantPast
                dates[note.path] = d
                resolvedUpdatedAt = d
            }
            #endif
            let fields = PathMetadataStore.loroFields(
                createdAt: resolvedCreatedAt,
                createdByID: note.createdById.flatMap(UUID.init(uuidString:)),
                createdByName: note.createdByName,
                updatedAt: resolvedUpdatedAt > .distantPast ? resolvedUpdatedAt : nil,
                updatedByID: note.updatedById.flatMap(UUID.init(uuidString:)),
                updatedByName: note.updatedByName
            )
            if !fields.isEmpty {
                loroFieldsByPath[note.path] = fields
            }
        }
        if pathMetadata.replaceSource(.loro, byPath: loroFieldsByPath) {
            pathMetadataTick &+= 1
        }
        let pending = Set(saved.filter(\.pending).map(\.path))
        let remoteRoster = snapshot.remoteRoster
        if groupID != snapshot.remoteGroupID { groupID = snapshot.remoteGroupID }
        if groupName != snapshot.groupName { groupName = snapshot.groupName }
        if autoHidePropertyKeys != snapshot.hiddenProperties { autoHidePropertyKeys = snapshot.hiddenProperties }
        let previousHiddenSig = hiddenSettingsSignature
        let previousSortCollapseSig = folderSortAndCollapseSignature
        let propertyRegistryChanged = (propertyRegistry != snapshot.propertyRegistry)
        if propertyRegistryChanged {
            propertyRegistry = snapshot.propertyRegistry
        }
        var pathSettingsChanged = false
        if sharedPathSettings != snapshot.decodedPathSettings {
            folderTitleRules = snapshot.folderTitleRules
            sharedPathSettings = snapshot.decodedPathSettings
            quickActionsRevisionTick += 1
            pathSettingsChanged = true
        }
        if layouts != snapshot.personLayouts {
            layouts = snapshot.personLayouts
            pathSettingsChanged = true
        }
        if startPageLogicalPath != snapshot.startPageLogicalPath {
            startPageLogicalPath = snapshot.startPageLogicalPath
        }
        if resolvedStartPageStoragePath != snapshot.resolvedStartPageStoragePath {
            resolvedStartPageStoragePath = snapshot.resolvedStartPageStoragePath
        }
        let latestLocal = localSettingsStore.load()
        if localSettings != latestLocal {
            localSettings = latestLocal
            quickActionsRevisionTick += 1
            pathSettingsChanged = true
        }
        let hiddenSettingsChanged = (hiddenSettingsSignature != previousHiddenSig)
        let sortCollapseSettingsChanged = (folderSortAndCollapseSignature != previousSortCollapseSig)
        let changed = (previous != files)
        updateFiles(files, createdAt: createdDates, modifiedAt: dates)
        if hiddenSettingsChanged || propertyRegistryChanged || resolvedPropertiesChanged || archiveScopeChanged {
            sidebarRevisionTick += 1
            todosRevisionTick += 1
            viewsDefinitionRevisionTick += 1
            if hiddenSettingsChanged {
                directoryTopologyRevision += 1
            }
            linkMetadataTick += 1
            pinnedViewSummariesTick += 1
            bumpRevisionTick(notifyUI: true)
            notifyMetadataIndexChanged()
        } else if pathSettingsChanged {
            sidebarRevisionTick += 1
            if sortCollapseSettingsChanged {
                directoryTopologyRevision += 1
            }
            linkMetadataTick += 1
            notifyMetadataIndexChanged()
        }
        if changed {
            let changes = snapshot.viewedChanges.flatMap { path, changes in
                path == viewedNoteForChanges?() ? changes : nil
            } ?? []
            didReloadFromRemote?(previous, files, changes)
        }
        if let peerAssets = snapshot.peerAssets {
            var assetUpdated = false
            var nextMetas: [String: PeerAssetMeta] = [:]
            nextMetas.reserveCapacity(peerAssets.count)
            for asset in peerAssets {
                let lower = asset.path.lowercased()
                nextMetas[lower] = asset
                if let prev = assetMetasByLowerPath[lower] {
                    if prev.blake3Hash != asset.blake3Hash
                        || prev.byteLen != asset.byteLen
                        || prev.localPath != asset.localPath
                        || prev.path != asset.path {
                        WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: prev.path))
                        WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: asset.path))
                        assetUpdated = true
                    }
                } else {
                    assetUpdated = true
                }
            }
            for (lower, prev) in assetMetasByLowerPath where nextMetas[lower] == nil {
                WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: prev.path))
                assetUpdated = true
            }
            if folderIconAssetByDirectory != snapshot.folderIcons {
                folderIconAssetByDirectory = snapshot.folderIcons
                cachedNoteIconsAssetTick = -1
                assetUpdated = true
            }
            if assetUpdated {
                assetMetasByLowerPath = nextMetas
                cachedNoteIconsAssetTick = -1
                assetRevisionTick += 1
            }
        }
        if pendingPaths != pending { pendingPaths = pending }
        let fingerprints = saved.map {
            SeenNoteFingerprint(
                noteID: $0.noteId,
                path: $0.path,
                remoteVersion: $0.remoteVersion,
                contentHash: $0.contentHash
            )
        }
        latestNoteFingerprints = Dictionary(
            fingerprints.map { ($0.path.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let syncSnapshot = snapshot.syncSnapshot
        var nextUnseen = seenStore.reconcile(
            notes: fingerprints,
            isInitialSyncComplete: syncSnapshot.isInitialSyncComplete,
            isDownloadingMissing: syncSnapshot.isDownloadingMissing
        )
        if isAppActive, let visiblePath = activeVisiblePath {
            let lowerVisible = visiblePath.lowercased()
            if nextUnseen.contains(lowerVisible), let fp = latestNoteFingerprints[lowerVisible] {
                seenStore.markSeen([fp])
                nextUnseen.remove(lowerVisible)
            }
        }
        if unseenPaths != nextUnseen {
            unseenPaths = nextUnseen
        }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        let visibleRoster = reviewRoster ?? remoteRoster
        #else
        let visibleRoster = remoteRoster
        #endif
        if let visibleRoster, roster != visibleRoster { roster = visibleRoster }
        if let gid = groupID, let gname = groupName {
            didUpdateGroupMetadata?(gid, gname, roster?.choices.count ?? 0)
        }
        notifyChangeObservers(.contentChanged)
    }

    var activeVisiblePath: String? {
        visibleNoteStack.last?.path
    }

    func setAppActive(_ active: Bool) {
        guard isAppActive != active else { return }
        isAppActive = active
        folderWatcher?.setPaused(!active)
        if active, let visiblePath = activeVisiblePath {
            markNoteSeen(path: visiblePath)
        }
    }

    func beginViewing(token: UUID, path: String) {
        visibleNoteStack.removeAll { $0.token == token }
        visibleNoteStack.append((token: token, path: path))
        launcherHistory.recordUse(target: LauncherRanker.pathTarget(forStoragePath: path, pathCatalog: pathCatalog))
        MainThreadHitchWatchdog.shared.recordBreadcrumb(
            category: "navigation",
            detail: "Opened \(URL(fileURLWithPath: path).lastPathComponent)"
        )
        if isAppActive {
            markNoteSeen(path: path)
        }
    }

    func recentlyOpenedNoteDates() -> [String: Date] {
        var result: [String: Date] = [:]
        for (target, entry) in launcherHistory.allEntries() {
            if case .path(let logicalPath) = target,
               let storagePath = pathCatalog.resolveStoragePath(for: logicalPath) {
                let lower = storagePath.lowercased()
                if let existing = result[lower] {
                    if entry.lastUsedAt > existing { result[lower] = entry.lastUsedAt }
                } else {
                    result[lower] = entry.lastUsedAt
                }
            }
        }
        return result
    }

    func recentlyOpenedNotePaths(within interval: TimeInterval = 3600, now: Date = Date()) -> Set<String> {
        let cutoff = now.addingTimeInterval(-interval)
        return Set(recentlyOpenedNoteDates().compactMap { $0.value >= cutoff ? $0.key : nil })
    }

    func endViewing(token: UUID) {
        let wasTop = (visibleNoteStack.last?.token == token)
        visibleNoteStack.removeAll { $0.token == token }
        if wasTop, isAppActive, let revealedPath = activeVisiblePath {
            markNoteSeen(path: revealedPath)
        }
    }

    func markNoteSeen(path: String) {
        markNotesSeen(paths: [path])
    }

    func markNotesSeen(paths rawPaths: [String]) {
        guard !rawPaths.isEmpty else { return }
        let matched = rawPaths.compactMap { latestNoteFingerprints[$0.lowercased()] }
        guard !matched.isEmpty else { return }
        seenStore.markSeen(matched)
        var nextUnseen = unseenPaths
        for fp in matched {
            nextUnseen.remove(fp.path.lowercased())
        }
        if unseenPaths != nextUnseen {
            unseenPaths = nextUnseen
        }
    }

    func copyNotesForOfflineUse(to local: WorkspaceStore) throws {
        let localNotes = local.notes
        let drafts = failedDrafts.mapValues(\.markdown)
        let saved = try notes.localEditorSnapshot().notes
        for note in saved {
            try localNotes.saveNote(path: note.path, markdown: drafts[note.path] ?? note.markdown)
        }
        let savedPaths = Set(saved.map(\.path))
        for (path, draft) in drafts where !savedPaths.contains(path) {
            try localNotes.saveNote(path: path, markdown: draft)
        }
        if let savedAssets = try? notes.listAssets() {
            for asset in savedAssets {
                if let localPath = try? notes.localAssetPath(path: asset.path) {
                    _ = try? localNotes.importAssetFromFile(srcFilePath: localPath, targetAssetPath: asset.path)
                }
            }
        }
        if local.profileStore.storageDirectory != profileStore.storageDirectory {
            if !displayName.isEmpty { try local.setDisplayName(displayName) }
            if avatarData != nil { try local.setAvatarData(avatarData) }
        }
        try local.reload()
    }

    func scheduleReconcileFolder(forceReload: Bool = false, notifyExternalEdit: Bool = true) {
        if reconcileTask != nil {
            hasPendingReconcile = true
            pendingReconcileForceReload = pendingReconcileForceReload || forceReload
            pendingReconcileNotifyExternalEdit = pendingReconcileNotifyExternalEdit || notifyExternalEdit
            return
        }
        reconcileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainReconcileFolder(
                initialForceReload: forceReload,
                initialNotifyExternalEdit: notifyExternalEdit
            )
            self.reconcileTask = nil
        }
    }

    func reconcileFolderAsync(forceReload: Bool = false, notifyExternalEdit: Bool = true) async {
        scheduleReconcileFolder(forceReload: forceReload, notifyExternalEdit: notifyExternalEdit)
        await reconcileTask?.value
    }

    private func drainReconcileFolder(
        initialForceReload: Bool,
        initialNotifyExternalEdit: Bool
    ) async {
        var nextForceReload = initialForceReload
        var nextNotifyExternalEdit = initialNotifyExternalEdit
        while !Task.isCancelled {
            let forceReload = nextForceReload
            let notifyExternalEdit = nextNotifyExternalEdit
            do {
                if let folder {
                    try folder.validateAccessible()
                }
                let localNotes = notes
                let changed = try await Task.detached(priority: .utility) {
                    try localNotes.reconcileFolder()
                }.value
                guard !Task.isCancelled else { return }
                folderUnavailable = false
                if changed || forceReload {
                    MainThreadHitchWatchdog.shared.recordBreadcrumb(
                        category: "sync",
                        detail: changed ? "Reconciled folder changes" : "Reloaded workspace"
                    )
                    try await reloadAsync()
                }
                if changed && notifyExternalEdit {
                    didReconcileExternalEdit?()
                }
            } catch {
                if folder != nil {
                    folderUnavailable = true
                }
            }
            guard hasPendingReconcile else { break }
            hasPendingReconcile = false
            nextForceReload = pendingReconcileForceReload
            nextNotifyExternalEdit = pendingReconcileNotifyExternalEdit
            pendingReconcileForceReload = false
            pendingReconcileNotifyExternalEdit = false
        }
    }

    private func updateFiles(_ files: [String: String], createdAt: [String: Date], modifiedAt: [String: Date]) {
        if markdown != files || createdAtByPath != createdAt || modifiedAtByPath != modifiedAt {
            let pathsChanged = (paths.count != files.count || paths.contains(where: { files[$0] == nil }))
            var sidebarChanged = pathsChanged
            var topologyChanged = pathsChanged
            for cachedPath in Array(sidebarSignatureByPath.keys) where files[cachedPath] == nil {
                sidebarSignatureByPath.removeValue(forKey: cachedPath)
            }
            for (path, newText) in files {
                guard let oldText = markdown[path] else {
                    sidebarChanged = true
                    topologyChanged = true
                    sidebarSignatureByPath.removeValue(forKey: path)
                    continue
                }
                if oldText != newText {
                    if !sidebarChanged || !topologyChanged {
                        let oldSig = sidebarSignatureByPath[path]
                            ?? WorkspaceSidebarTree.sidebarSignature(
                                forPath: path,
                                markdown: oldText,
                                pathCatalog: pathCatalog
                            )
                        let newSig = WorkspaceSidebarTree.sidebarSignature(
                            forPath: path,
                            markdown: newText,
                            pathCatalog: pathCatalog
                        )
                        sidebarSignatureByPath[path] = newSig
                        if oldSig != newSig {
                            sidebarChanged = true
                        }
                        if newSig.changesTopology(from: oldSig) {
                            topologyChanged = true
                        }
                    } else {
                        sidebarSignatureByPath.removeValue(forKey: path)
                    }
                }
            }
            markdown = files
            createdAtByPath = createdAt
            modifiedAtByPath = modifiedAt
            if pathsChanged {
                paths = files.keys.sorted()
                // Clear cached signatures because pathCatalog resolution changed for surviving notes.
                sidebarSignatureByPath.removeAll(keepingCapacity: true)
                let resolvedStart = (try? notes.resolvedStartPagePath()) ?? nil
                if resolvedStartPageStoragePath != resolvedStart {
                    resolvedStartPageStoragePath = resolvedStart
                }
            }
            if sidebarChanged {
                sidebarRevisionTick += 1
            }
            if topologyChanged {
                directoryTopologyRevision += 1
            }
            todosRevisionTick += 1
            viewsDefinitionRevisionTick += 1
            linkMetadataTick += 1
            pinnedViewSummariesTick += 1
            bumpRevisionTick(notifyUI: true)
            notifyMetadataIndexChanged()
        }
    }

    private struct TodoFrontmatterSignature: Equatable {
        let propertiesSource: String
        let isArchived: Bool
    }

    private static func todoFrontmatterSignature(for markdown: String?) -> TodoFrontmatterSignature {
        guard let markdown,
              markdown == "---"
                || markdown.utf8.starts(with: "---\n".utf8)
                || markdown.utf8.starts(with: "---\r\n".utf8) else {
            return TodoFrontmatterSignature(propertiesSource: "", isArchived: false)
        }
        let doc = NoteDocument(markdown)
        return TodoFrontmatterSignature(propertiesSource: doc.propertiesSource, isArchived: doc.isArchived)
    }

    var currentMemberReference: String? {
        if let roster, let current = roster.currentMember {
            return current.reference(in: roster)
        }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var index: WorkspaceIndex {
        let currentRosterSignature = WorkspaceMentions.RosterSignature(roster: roster)
        let currentHiddenSignature = hiddenSettingsSignature
        if cachedIndexTick != revisionTick
            || cachedIndexAssetTick != assetRevisionTick
            || cachedIndexRosterSignature != currentRosterSignature
            || cachedIndexHiddenSignature != currentHiddenSignature
            || cachedIndexPropertyRegistry != propertyRegistry {
            let hasAnyHidden = currentHiddenSignature.hasAnyHiddenPath
            indexBuildCount += 1
            cachedIndex = indexPages.build(
                paths: paths,
                textForPath: { self.failedDrafts[$0]?.markdown ?? self.markdown[$0] ?? "" },
                modifiedAtForPath: { self.modifiedAtByPath[$0] ?? .distantPast },
                createdAtForPath: { self.createdAtByPath[$0] },
                roster: roster,
                propertyRegistry: propertyRegistry,
                isHiddenScope: hasAnyHidden ? { scopePath in
                    currentHiddenSignature.isHidden(scopePath: scopePath)
                } : nil,
                pathCatalog: pathCatalog,
                archiveAncestors: archiveAncestors,
                activePaths: activeFilePaths,
                resolvedPropertiesByPath: resolvedPropertyRows
            )
            cachedIndexTick = revisionTick
            cachedIndexAssetTick = assetRevisionTick
            cachedIndexRosterSignature = currentRosterSignature
            cachedIndexHiddenSignature = currentHiddenSignature
            cachedIndexPropertyRegistry = propertyRegistry
        }
        return cachedIndex
    }

    /// Cached logical paths for all workspace notes, keyed on `directoryTopologyRevision`
    /// so Inspector/picker views avoid O(N) `pathCatalog.logicalPath` FFI calls on every render.
    var allLogicalPaths: [String] {
        if cachedAllLogicalPathsTopologyRevision != directoryTopologyRevision {
            let catalog = pathCatalog
            cachedAllLogicalPaths = paths.map { catalog.logicalPath(forStorage: $0) }
            cachedAllLogicalPathsTopologyRevision = directoryTopologyRevision
        }
        return cachedAllLogicalPaths
    }

    private var currentLinkMetadataCacheKey: LinkMetadataCacheKey {
        LinkMetadataCacheKey(
            linkMetadataTick: linkMetadataTick,
            directoryTopologyRevision: directoryTopologyRevision,
            assetRevisionTick: assetRevisionTick,
            showHiddenPaths: showHiddenPaths,
            hiddenSignature: hiddenSettingsSignature
        )
    }

    /// Lightweight link/directory metadata index keyed on `linkMetadataTick` and
    /// `directoryTopologyRevision` (NEVER invalidated by plain-prose `revisionTick`).
    var linkMetadata: WorkspaceLinkMetadataIndex {
        let key = currentLinkMetadataCacheKey
        if cachedLinkMetadataKey == key {
            return cachedLinkMetadata
        }
        let hiddenSignature = key.hiddenSignature
        let hasAnyHidden = hiddenSignature.hasAnyHiddenPath
        cachedLinkMetadata = linkMetadataCache.build(
            paths: paths,
            textForPath: { self.failedDrafts[$0]?.markdown ?? self.markdown[$0] ?? "" },
            modifiedAtForPath: { self.modifiedAtByPath[$0] ?? .distantPast },
            createdAtForPath: { self.createdAtByPath[$0] },
            isHiddenScope: hasAnyHidden ? { scopePath in
                hiddenSignature.isHidden(scopePath: scopePath)
            } : nil,
            pathCatalog: pathCatalog,
            archiveAncestors: archiveAncestors,
            activePaths: activeFilePaths
        )
        cachedLinkMetadataKey = key
        return cachedLinkMetadata
    }

    func linkMetadataEntry(forPath path: String) -> WorkspaceEntrySummary? {
        linkMetadata.entry(forPath: path)
    }

    func linkedNoteSummary(_ target: String?, from sourcePath: String) -> WorkspaceEntrySummary? {
        if sourcePath.isEmpty, let target, let direct = linkMetadata.entry(forPath: target) {
            return direct
        }
        return linkMetadata.linkedNote(target, from: sourcePath)
    }

    var linkMetadataContacts: [WorkspaceEntrySummary] {
        linkMetadata.contacts
    }

    var linkMetadataAllPropertyKeys: [String] {
        linkMetadata.allPropertyKeys
    }

    func directoryCards(
        forDocumentPath documentPath: String,
        excludingLinkedStoragePaths linkedPaths: Set<String> = [],
        includeHidden: Bool = false,
        sort: SortSpec? = nil
    ) -> [WorkspaceEntrySummary] {
        let cacheKey = currentLinkMetadataCacheKey
        if cachedDirectoryCardsKey != cacheKey {
            cachedDirectoryCards.removeAll(keepingCapacity: true)
            cachedDirectoryCardsKey = cacheKey
        }
        let entryKey = DirectoryCardsCacheKey(
            documentLowerPath: documentPath.lowercased(),
            includeHidden: includeHidden,
            sort: sort
        )
        let meta = linkMetadata
        let unfiltered: [WorkspaceEntrySummary]
        if let cached = cachedDirectoryCards[entryKey] {
            unfiltered = cached
        } else {
            unfiltered = WorkspaceIndex.directoryCards(
                entries: meta.entries,
                isDocumentContact: meta.isContact(path: documentPath),
                pathCatalog: meta.pathCatalog,
                forDocumentPath: documentPath,
                excludingLinkedStoragePaths: [],
                includeHidden: includeHidden,
                sort: sort,
                sortContext: currentItemSortContext
            )
            cachedDirectoryCards[entryKey] = unfiltered
        }
        return WorkspaceIndex.filterDirectoryCards(
            unfiltered,
            excludingLinkedStoragePaths: linkedPaths,
            pathCatalog: meta.pathCatalog
        )
    }

    func searchNoteSummaries(
        query rawQuery: String,
        limit: Int = 8,
        excludingPath excludedPath: String? = nil,
        includeViews: Bool = false,
        allowEmptyQuery: Bool = false
    ) -> [WorkspaceEntrySummary] {
        guard limit > 0 else { return [] }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !WorkspacePath.isExternalURL(query) else { return [] }
        let candidates = linkMetadata.entries.filter { entry in
            (excludedPath == nil || entry.path != excludedPath)
                && (includeViews || !entry.isView)
                && !entry.isArchived
                && (showHiddenPaths || !entry.isHidden)
        }
        if query.isEmpty {
            guard allowEmptyQuery else { return [] }
            return Array(candidates.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit))
        }
        let catalog = pathCatalog
        return Array(
            candidates
                .filter { entry in
                    entry.title.localizedCaseInsensitiveContains(query)
                        || catalog.logicalPath(forStorage: entry.path).localizedCaseInsensitiveContains(query)
                        || entry.path.localizedCaseInsensitiveContains(query)
                }
                .prefix(limit)
        )
    }

    func matchingLinkCandidates(
        query rawQuery: String,
        excludingPath parentPath: String,
        limit: Int = 8,
        allowEmptyQuery: Bool = false
    ) -> [WorkspaceEntrySummary] {
        searchNoteSummaries(
            query: rawQuery,
            limit: limit,
            excludingPath: parentPath,
            includeViews: false,
            allowEmptyQuery: allowEmptyQuery
        )
    }

    func checklistPreview(forPath rawPath: String) -> String? {
        guard let path = notePath(rawPath) else { return nil }
        let source = text(for: path)
        if let cached = checklistPreviewCache[path], cached.source == source {
            return cached.preview
        }
        let document = NoteDocument(source)
        let blocks = MarkdownBlocks.parse(document.body)
        let previewBody = blocks.filter { !$0.isChecklist }.map(\.rawText).joined(separator: "\n")
        let explicitTitle: String?
        if let first = blocks.first(where: { !$0.rawText.trimmingCharacters(in: .whitespaces).isEmpty }),
           case .heading(_, let isImplicit) = first.kind, !isImplicit {
            explicitTitle = NoteSummary.explicitTitle(from: document.body)
        } else {
            explicitTitle = nil
        }
        let preview = WorkspaceIndex.twoLinePreview(from: previewBody, omittingTitle: explicitTitle)
        if checklistPreviewCache.count >= 256 {
            checklistPreviewCache.removeAll(keepingCapacity: true)
        }
        checklistPreviewCache[path] = (source: source, preview: preview)
        return preview
    }

    private func cachedSidebarSignature(forPath path: String) -> WorkspaceSidebarTree.SidebarSignature? {
        guard let source = failedDrafts[path]?.markdown ?? markdown[path] else { return nil }
        if let cached = sidebarSignatureByPath[path] {
            return cached
        }
        let signature = WorkspaceSidebarTree.sidebarSignature(
            forPath: path,
            markdown: source,
            pathCatalog: pathCatalog
        )
        sidebarSignatureByPath[path] = signature
        return signature
    }

    var sidebarTree: [WorkspaceSidebarNode] {
        if cachedSidebarTick != sidebarRevisionTick {
            let includeHidden = showHiddenPaths
            let hasAnyHidden = hasAnyHiddenPaths
            let baseTree = WorkspaceSidebarTree.build(
                from: linkMetadata.entries,
                pathCatalog: pathCatalog,
                textForPath: { self.text(for: $0) },
                signatureForPath: { self.cachedSidebarSignature(forPath: $0) },
                includeHidden: includeHidden,
                isHiddenDirectory: hasAnyHidden ? { dir in
                    self.isHidden(scopePath: "/\(dir)")
                } : nil,
                sortForDirectory: { dir in
                    let scope = dir.isEmpty ? "/" : "/\(dir)"
                    return self.folderSort(forScopePath: scope)
                },
                sortContext: currentItemSortContext
            )
            cachedSidebarTree = WorkspaceSidebarTree.insertingPluginMounts(
                pluginHost.mountPoints,
                virtualChildrenByPath: pluginHost.virtualChildrenByPath,
                includeHidden: showHiddenPaths,
                isHiddenPath: { logicalPath in
                    self.isHidden(scopePath: logicalPath)
                },
                into: baseTree
            )
            cachedSidebarTick = sidebarRevisionTick
        }
        return cachedSidebarTree
    }

    func bumpSidebarRevisionForPluginUpdate() {
        sidebarRevisionTick += 1
    }

    private func sidebarOrderWouldChangeForUpdatedAt(
        ancestorScope: String,
        writtenPath: String,
        writtenScope: String,
        sortSpec: SortSpec,
        newUpdatedAt: Date
    ) -> Bool {
        guard cachedSidebarTick == sidebarRevisionTick else { return true }
        guard let children = sidebarChildren(atScope: ancestorScope, in: cachedSidebarTree) else {
            return true
        }
        guard children.count > 1 else { return false }

        let writtenLower = writtenPath.lowercased()
        let writtenScopeLower = writtenScope.lowercased()
        guard let affectedIndex = children.firstIndex(where: { node in
            if node.notePath.caseInsensitiveCompare(writtenPath) == .orderedSame {
                return true
            }
            // Only virtual folders without a README/companion note roll up descendant updatedAt.
            guard node.id.hasPrefix("dir:") else { return false }
            let dir = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !dir.isEmpty else { return false }
            let dirScopeLower = "/\(dir.lowercased())"
            return writtenScopeLower == dirScopeLower
                || writtenScopeLower.hasPrefix("\(dirScopeLower)/")
                || writtenLower.hasPrefix("\(dir.lowercased())/")
        }) else {
            // Note is absent from this folder's sidebar children (e.g. hidden checklist leaf,
            // contact, archived note, or inside a README/companion folder whose updatedAt does not roll up).
            return false
        }

        if let firstClause = sortSpec.clauses.first,
           firstClause.key == .updatedAt,
           firstClause.direction == .descending,
           affectedIndex == 0 {
            return false
        }

        let affectedID = children[affectedIndex].id
        let sortContext = currentItemSortContext
        let meta = linkMetadata
        let resorted = ItemSorter.sort(children, by: sortSpec) { node in
            let entry = meta.entry(forPath: node.notePath)
            let updatedAt: Date? = node.id == affectedID
                ? max(node.updatedAt ?? .distantPast, newUpdatedAt)
                : (node.updatedAt ?? entry?.updatedAt)
            return SortableItem(
                title: node.title,
                canonicalPath: node.notePath,
                createdAt: node.createdAt ?? entry?.createdAt,
                updatedAt: updatedAt,
                lastPresence: sortContext.lastPresence(forPath: node.notePath),
                matchingCount: nil,
                resolvedProperties: sortContext.properties(for: node.notePath),
                roster: sortContext.roster
            )
        }
        return resorted.map(\.id) != children.map(\.id)
    }

    private func sidebarChildren(
        atScope scope: String,
        in nodes: [WorkspaceSidebarNode]
    ) -> [WorkspaceSidebarNode]? {
        let normalized = LayeredSettingsResolver.normalizePath(scope)
        if normalized == "/" {
            return nodes
        }
        for node in nodes {
            if node.logicalPath.caseInsensitiveCompare(normalized) == .orderedSame {
                return node.children ?? []
            }
            if let children = node.children,
               let found = sidebarChildren(atScope: normalized, in: children) {
                return found
            }
        }
        return nil
    }

    func readOnlyMetadataFields(for rawPath: String) -> [PathMetadataField] {
        guard let path = notePath(rawPath) else { return [] }
        return pathMetadata.readOnlyFields(for: path)
    }

    struct NotesRowPropertyOption: Identifiable {
        let key: RowPropertyKey
        let label: String
        var id: RowPropertyKey { key }
    }

    func documentTitleProperties(for path: String, document: NoteDocument) -> [PathMetadataField] {
        guard !folderTitleRules.isEmpty else { return [] }
        let scope = LayeredSettingsResolver.scopePath(forNotePath: path, in: pathCatalog)
        guard let keys = LayeredSettingsResolver.folderTitleProperties(at: scope, rules: folderTitleRules),
              !keys.isEmpty else { return [] }

        let selection = Set(keys)
        let frontmatter: [PathMetadataField] = document.userProperties.compactMap { property in
            let key = property.id
            guard selection.contains(key), !pluginHost.pluginOwnedPropertyKeys.contains(key) else { return nil }
            let type = propertyRegistry.resolvedType(forKey: key, sampleRawValue: property.value)
            let value = PropertySchema.formattedSummaryValue(
                PropertySchema.parseValue(property.value, as: type),
                raw: property.value,
                roster: roster,
                showUnresolvedReference: false
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            return PathMetadataField(
                key: key,
                label: property.key,
                value: .text(value),
                isReadOnly: false,
                source: .frontmatter
            )
        }
        let fields = pathMetadata.fields(for: notePath(path) ?? path, frontmatter: frontmatter)
        return keys.compactMap { key in
            fields.first { field in
                guard PropertySchema.normalizeKey(field.key) == key else { return false }
                if case .text(let value) = field.value {
                    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return true
            }
        }
    }

    func documentPropertyLabels(excludingMetadata keys: Set<String> = []) -> [String: String] {
        var labels = pathMetadata.fieldLabelsByKey.filter { !keys.contains($0.key) }
        for key in linkMetadataAllPropertyKeys + propertyRegistry.allRegisteredKeys {
            let normalized = PropertySchema.normalizeKey(key)
            if labels[normalized] == nil { labels[normalized] = key }
        }
        return labels
    }

    var notesRowPropertyOptions: [NotesRowPropertyOption] {
        let labels = documentPropertyLabels(excludingMetadata: ["updated_at", "unread"])
        return [
            NotesRowPropertyOption(key: .status, label: "Status"),
            NotesRowPropertyOption(key: .updatedAt, label: "Updated"),
            NotesRowPropertyOption(key: .unread, label: "Unread"),
        ] + labels.keys.sorted().compactMap { key in
            guard key != "status", let label = labels[key] else { return nil }
            return NotesRowPropertyOption(key: .custom(key), label: key == "unread" ? "Unread (property)" : label)
        }
    }

    func notesRowMetadata(
        for entry: WorkspaceEntrySummary, selection: [RowPropertyKey], isUnread: Bool
    ) -> NotesRowMetadata {
        guard !selection.isEmpty else { return .init() }
        let metadata = pathMetadata.fields(for: entry.path)
        let observations = queryPropertyRows.row(for: entry.path) ?? [:]
        let fields = selection.compactMap { key -> NotesRowMetadata.Field? in
            if key == .unread { return nil }
            if key == .updatedAt {
                guard entry.updatedAt > .distantPast else { return nil }
                return .init(label: "Updated", text: PathMetadataValue.date(entry.updatedAt).displayText())
            }
            guard let name = key == .status ? "status" : key.customName,
                  let observed = observations[name] else { return nil }
            let label = key == .status ? "Status" :
                metadata.first(where: { PropertySchema.normalizeKey($0.key) == name })?.label ?? name
            let type = PropertyType(ffi: observed.propertyType)
            let text = PropertySchema.formattedSummaryValue(
                PropertySchema.parseValue(observed.raw, as: type), raw: observed.raw, roster: roster
            )
            return text.isEmpty ? nil : .init(label: label, text: text, isStatus: key == .status)
        }
        return NotesRowMetadata(showsUnread: isUnread && selection.contains(.unread), fields: fields)
    }

    func createdAt(for rawPath: String) -> Date? {
        guard let path = notePath(rawPath) else { return nil }
        return createdAtByPath[path]
    }

    func modifiedAt(for rawPath: String) -> Date {
        guard let path = notePath(rawPath) else { return .distantPast }
        return modifiedAtByPath[path] ?? .distantPast
    }

    @discardableResult
    func importAsset(fromFileURL fileURL: URL, atAssetPath rawPath: String) throws -> PeerAssetMeta {
        guard let normalized = WorkspacePath.normalizeAsset(rawPath) else {
            throw WorkspaceError.Save
        }
        let meta = try notes.importAssetFromFile(srcFilePath: fileURL.path, targetAssetPath: normalized)
        assetMetasByLowerPath[meta.path.lowercased()] = meta
        WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: meta.path))
        folderIconAssetByDirectory = (try? notes.folderIconAssets()) ?? folderIconAssetByDirectory
        cachedNoteIconsAssetTick = -1
        sidebarSignatureByPath.removeAll(keepingCapacity: true)
        assetRevisionTick += 1
        linkMetadataTick += 1
        notifyMetadataIndexChanged()
        didSave?()
        return meta
    }

    /// Streams a local file into the note's companion directory (`path1/photo.jpg`, root `/` -> `photo.jpg`),
    /// reusing identical `(path, blake3_hash)` entries and disambiguating only on byte-different collisions.
    func importAttachmentThrowing(
        fromFileURL fileURL: URL,
        originalFilename: String,
        forNotePath sourcePath: String
    ) throws -> (assetPath: String, markdown: String) {
        guard let normalizedNote = WorkspacePath.normalize(sourcePath) else {
            throw WorkspaceWriteError.invalidPath(sourcePath)
        }
        let contentHash = try hashFileBlake3(filePath: fileURL.path)
        let companionDir = pathCatalog.companionDirectory(forStorage: normalizedNote)
        guard let proposedPath = proposeAssetPath(
            companionDir: companionDir,
            originalFilename: originalFilename,
            existing: Array(assetMetasByLowerPath.values),
            newBlake3Hash: contentHash
        ) else {
            throw WorkspaceWriteError.invalidPath(originalFilename)
        }
        let meta = try importAsset(fromFileURL: fileURL, atAssetPath: proposedPath)
        let label = WorkspacePath.attachmentKind(for: meta.path) == .image ? "Photo" : URL(fileURLWithPath: meta.path).lastPathComponent
        let markdown = WorkspaceMedia.markdownAttachmentSyntax(
            for: meta.path,
            from: normalizedNote,
            label: label
        )
        return (meta.path, markdown)
    }

    func importAttachment(
        fromFileURL fileURL: URL,
        originalFilename: String,
        forNotePath sourcePath: String
    ) -> (assetPath: String, markdown: String)? {
        try? importAttachmentThrowing(
            fromFileURL: fileURL,
            originalFilename: originalFilename,
            forNotePath: sourcePath
        )
    }

    func importPhoto(
        _ image: UIImage,
        originalFilename: String = "photo.jpg",
        forNotePath sourcePath: String
    ) -> (assetPath: String, markdown: String)? {
        guard let jpeg = WorkspaceMedia.prepareJPEGData(from: image) else { return nil }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-photo-\(UUID().uuidString).jpg")
        do {
            try jpeg.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            return importAttachment(
                fromFileURL: tempURL,
                originalFilename: originalFilename,
                forNotePath: sourcePath
            )
        } catch {
            return nil
        }
    }

    func localAssetURL(for rawPath: String) -> URL? {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else { return nil }
        guard let localPath = try? notes.localAssetPath(path: path) else { return nil }
        return URL(fileURLWithPath: localPath)
    }

    func assetMeta(for rawPath: String) -> PeerAssetMeta? {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else { return nil }
        return assetMetasByLowerPath[path.lowercased()]
    }

    func resolveAssetPath(_ rawTarget: String, relativeTo sourcePath: String) -> String? {
        pathCatalog.resolveEmbedAsset(rawTarget, from: sourcePath)
    }

    func image(for rawPath: String) -> UIImage? {
        guard let path = WorkspacePath.normalizeAsset(rawPath) else { return nil }
        return image(forNormalizedAssetPath: path)
    }

    func image(for rawTarget: String, relativeTo sourcePath: String) -> UIImage? {
        guard let resolved = pathCatalog.resolveEmbedAsset(rawTarget, from: sourcePath) else { return nil }
        return image(forNormalizedAssetPath: resolved)
    }

    private var missingAssetImagePaths: Set<String> = []
    private var missingAssetImageTick: Int = -1

    private func image(forNormalizedAssetPath path: String) -> UIImage? {
        if missingAssetImageTick != assetRevisionTick {
            missingAssetImagePaths.removeAll(keepingCapacity: true)
            missingAssetImageTick = assetRevisionTick
        }
        if missingAssetImagePaths.contains(path) {
            return nil
        }
        let image = WorkspaceMedia.cachedImage(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: path)) {
            guard let localPath = try? self.notes.localAssetPath(path: path) else { return nil }
            return try? Data(contentsOf: URL(fileURLWithPath: localPath), options: .mappedIfSafe)
        }
        if image == nil {
            missingAssetImagePaths.insert(path)
        }
        return image
    }

    func folderIconImage(forDirectory directory: String) -> UIImage? {
        guard let assetPath = folderIconAssetByDirectory[directory.lowercased()] else { return nil }
        return image(forNormalizedAssetPath: assetPath)
    }

    private func computeResolvedNoteIcon(forPath path: String, frontmatterIcon: String?) -> ResolvedNoteIcon? {
        if let frontmatterIcon {
            let trimmed = frontmatterIcon.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if WorkspacePath.attachmentKind(for: trimmed) == .image {
                guard let resolved = pathCatalog.resolveEmbedAsset(trimmed, from: path) else {
                    return nil
                }
                return .imageAsset(resolved)
            }
            return .text(trimmed)
        }
        let dirKey: String
        if pathCatalog.isFolderReadme(forStorage: path) {
            dirKey = WorkspacePath.parentDirectory(of: path).lowercased()
        } else {
            let companion = pathCatalog.companionDirectory(forStorage: path)
            guard !companion.isEmpty else { return nil }
            dirKey = companion.lowercased()
        }
        guard let assetPath = folderIconAssetByDirectory[dirKey] else { return nil }
        return .imageAsset(assetPath)
    }

    private func ensureNoteIconIndex() {
        let currentMeta = linkMetadata
        if cachedNoteIconsLinkTick == linkMetadataTick
            && cachedNoteIconsTopologyTick == directoryTopologyRevision
            && cachedNoteIconsAssetTick == assetRevisionTick {
            return
        }
        var icons: [String: ResolvedNoteIcon] = [:]
        var sources: [String: String?] = [:]
        icons.reserveCapacity(currentMeta.entries.count)
        sources.reserveCapacity(currentMeta.entries.count)
        for entry in currentMeta.entries {
            let key = entry.path.lowercased()
            sources[key] = entry.icon
            if let resolved = computeResolvedNoteIcon(forPath: entry.path, frontmatterIcon: entry.icon) {
                icons[key] = resolved
            }
        }
        cachedNoteIconsByLowerPath = icons
        cachedNoteIconSourceByLowerPath = sources
        cachedNoteIconsLinkTick = linkMetadataTick
        cachedNoteIconsTopologyTick = directoryTopologyRevision
        cachedNoteIconsAssetTick = assetRevisionTick
    }

    func resolvedNoteIcon(forPath path: String, frontmatterIcon: String? = nil) -> ResolvedNoteIcon? {
        ensureNoteIconIndex()
        let key = path.lowercased()
        if let indexedSource = cachedNoteIconSourceByLowerPath[key], indexedSource == frontmatterIcon {
            return cachedNoteIconsByLowerPath[key]
        }
        return computeResolvedNoteIcon(forPath: path, frontmatterIcon: frontmatterIcon)
    }

    func noteIconImage(forPath path: String, frontmatterIcon: String? = nil) -> UIImage? {
        guard case .imageAsset(let assetPath) = resolvedNoteIcon(forPath: path, frontmatterIcon: frontmatterIcon) else {
            return nil
        }
        return image(forNormalizedAssetPath: assetPath)
    }

    func pluginNoteIcon(forPath path: String, frontmatterIcon: String? = nil) -> PluginIcon? {
        switch resolvedNoteIcon(forPath: path, frontmatterIcon: frontmatterIcon) {
        case .text(let value):
            return .text(value)
        case .imageAsset(let assetPath):
            guard let img = image(forNormalizedAssetPath: assetPath) else { return nil }
            let cacheKey = "\(WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: assetPath))@\(assetRevisionTick)"
            return .image(cacheKey: cacheKey, image: img)
        case nil:
            return nil
        }
    }

    func linkPresentation(for target: String, from sourcePath: String) -> PluginLinkPresentation? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !WorkspacePath.isExternalURL(trimmed) {
            guard let entry = linkedNoteSummary(trimmed, from: sourcePath) else { return nil }
            let icon = pluginNoteIcon(forPath: entry.path, frontmatterIcon: entry.icon)
                ?? entry.documentKind.typeSpecificSystemIcon.map(PluginIcon.systemSymbol)
            let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
            let subtitle = descriptions.short ?? descriptions.long
            return PluginLinkPresentation(title: entry.title, subtitle: subtitle, icon: icon)
        }

        guard let url = URL(string: trimmed) else { return nil }
        if url.scheme?.lowercased() == "spiti" {
            let brandIcon = SpitiBrandIcon.linkIcon
            if let deepLink = SpitiNoteDeepLink(url: url),
               deepLink.matches(groupID: groupID, groupName: groupName, matchesLocalWhenUnspecified: groupID == nil),
               case .note(let storagePath) = resolveSelection(forDeepLinkPath: deepLink.path),
               let entry = linkMetadataEntry(forPath: storagePath) {
                let noteIcon = pluginNoteIcon(forPath: entry.path, frontmatterIcon: entry.icon)
                    ?? entry.documentKind.typeSpecificSystemIcon.map(PluginIcon.systemSymbol)
                let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: entry)
                let subtitle = descriptions.short ?? descriptions.long
                return PluginLinkPresentation(
                    title: entry.title,
                    subtitle: subtitle,
                    icon: noteIcon ?? brandIcon
                )
            }
            return PluginLinkPresentation(title: nil, subtitle: nil, icon: brandIcon)
        }

        return pluginHost.linkPresentation(for: url)
    }

    func hasNoteIcon(forPath path: String, frontmatterIcon: String? = nil) -> Bool {
        switch resolvedNoteIcon(forPath: path, frontmatterIcon: frontmatterIcon) {
        case .text:
            return true
        case .imageAsset(let assetPath):
            return image(forNormalizedAssetPath: assetPath) != nil
        case nil:
            return false
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func setReviewModifiedAt(_ date: Date, for rawPath: String) {
        guard let path = notePath(rawPath) else { return }
        reviewModifiedAtOverrides[path] = date
        modifiedAtByPath[path] = date
        todosRevisionTick += 1
        pinnedViewSummariesTick += 1
        bumpRevisionTick(notifyUI: true)
    }
    #endif

    private func notePath(_ rawPath: String) -> String? {
        guard let path = WorkspacePath.normalize(rawPath) else { return nil }
        guard markdown[path] == nil, failedDrafts[path] == nil else { return path }
        return paths.first { $0.caseInsensitiveCompare(path) == .orderedSame } ?? path
    }

    func exists(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return markdown[path] != nil
    }

    func text(for rawPath: String) -> String {
        guard let path = notePath(rawPath) else { return "" }
        return failedDrafts[path]?.markdown ?? markdown[path] ?? ""
    }

    func noteSummary(
        for rawPath: String,
        pending: Bool = false,
        blocked: Bool = false,
        showsApproval: Bool = false
    ) -> NoteSummary {
        guard let path = notePath(rawPath) else {
            return NoteSummary(text: "", pending: pending, blocked: blocked, showsApproval: showsApproval)
        }
        if noteSummaryCacheRevisionTick != revisionTick {
            noteSummaryCache.removeAll(keepingCapacity: true)
            noteSummaryCacheRevisionTick = revisionTick
        }
        let key = NoteSummaryCacheKey(
            path: path,
            revisionTick: revisionTick,
            pending: pending,
            blocked: blocked,
            showsApproval: showsApproval
        )
        if let cached = noteSummaryCache[key] {
            return cached
        }
        let body = NoteDocument(text(for: path)).body
        let summary = NoteSummary(text: body, pending: pending, blocked: blocked, showsApproval: showsApproval)
        noteSummaryCache[key] = summary
        return summary
    }

    func isPending(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return pendingPaths.contains(path)
    }

    func didFailSave(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath) else { return false }
        return failedDrafts[path] != nil
    }

    var hasPendingChanges: Bool {
        !pendingPaths.isEmpty
    }

    var hasUnsavedDrafts: Bool { !failedDrafts.isEmpty }

    func setDisplayName(_ name: String) throws {
        try profileStore.saveDisplayName(name)
        displayName = profileStore.load().displayName
    }

    func setAvatarData(_ data: Data?) throws {
        try profileStore.saveAvatarData(data)
        avatarData = profileStore.load().avatarData
    }

    func setProfile(displayName: String, avatarData: Data?) throws {
        try profileStore.saveDisplayName(displayName)
        try profileStore.saveAvatarData(avatarData)
        let updated = profileStore.load()
        self.displayName = updated.displayName
        self.avatarData = updated.avatarData
    }

    func reloadProfile() {
        let updated = profileStore.load()
        if displayName != updated.displayName { displayName = updated.displayName }
        if avatarData != updated.avatarData { avatarData = updated.avatarData }
    }

    /// Reconciles the unified device profile (display name + avatar) with this group's roster.
    /// If the user already has a unified profile name, pushes their name and avatar to this group;
    /// otherwise adopts this group's current member identity as the initial unified profile.
    func reconcileProfileWithGroupRoster() {
        reloadProfile()
        guard groupName != nil, let currentMember = roster?.currentMember else { return }
        if !displayName.isEmpty {
            var updatedGroup = false
            if currentMember.name != displayName {
                if (try? notes.setDisplayName(name: displayName)) != nil {
                    updatedGroup = true
                }
            }
            if currentMember.avatarData != avatarData {
                if (try? notes.setAvatar(bytes: avatarData)) != nil {
                    updatedGroup = true
                }
            }
            if updatedGroup {
                try? reload()
            }
        } else {
            let memberName = currentMember.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !memberName.isEmpty {
                try? setDisplayName(memberName)
            }
            if avatarData == nil, let memberAvatar = currentMember.avatarData {
                try? setAvatarData(memberAvatar)
            } else if avatarData != nil, currentMember.avatarData != avatarData {
                if (try? notes.setAvatar(bytes: avatarData)) != nil {
                    try? reload()
                }
            }
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func setReviewRoster(_ roster: HouseholdRoster) {
        reviewRoster = roster
        self.roster = roster
    }

    func setReviewChanges(_ changes: [NoteChangeEntry], for rawPath: String) {
        guard let path = notePath(rawPath) else { return }
        reviewChangesOverrides[path] = changes
    }
    #endif

    var supportsChangeHistory: Bool {
        true
    }

    func noteChanges(for rawPath: String) -> [NoteChangeEntry] {
        guard let path = notePath(rawPath) else { return [] }
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let overridden = reviewChangesOverrides[path] {
            return overridden
        }
        #endif
        guard let rawChanges = try? notes.noteChanges(path: path) else { return [] }
        return rawChanges.enumerated().map { index, item in
            NoteChangeEntry.from(
                peerChange: item,
                isCurrent: index == 0,
                localDisplayName: displayName,
                roster: roster
            )
        }
    }

    func restoreVersion(of rawPath: String, markdown restored: String) throws {
        guard let path = notePath(rawPath) else { return }
        try beforeSave?(restored)
        let previousText = markdown[path]
        let backlinks = try notes.restoreNote(path: path, markdown: restored)
        let savedText = resolvedSavedText(for: path, fallback: restored)
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if var existing = reviewChangesOverrides[path] {
            let previous = existing.first?.markdown ?? previousText
            let diff = NoteLineDiff.diffLines(from: previous, to: restored)
            let added = diff.filter { $0.kind == .added }.count
            let removed = diff.filter { $0.kind == .removed }.count
            let demoted = existing.map { item in
                NoteChangeEntry(
                    id: item.id,
                    timestamp: item.timestamp,
                    authorID: item.authorID,
                    authorName: item.authorName,
                    isLocalDevice: item.isLocalDevice,
                    isFolderSync: item.isFolderSync,
                    isRestore: item.isRestore,
                    isCurrent: false,
                    markdown: item.markdown,
                    previousMarkdown: item.previousMarkdown,
                    addedLines: item.addedLines,
                    removedLines: item.removedLines
                )
            }
            let author = roster?.currentMember?.name ?? (displayName.isEmpty ? "You" : displayName)
            let restoredEntry = NoteChangeEntry(
                id: "restore-\(UUID().uuidString)",
                timestamp: Date(),
                authorID: roster?.currentMember?.id,
                authorName: author,
                isLocalDevice: true,
                isFolderSync: false,
                isRestore: true,
                isCurrent: true,
                markdown: restored,
                previousMarkdown: previous,
                addedLines: added,
                removedLines: removed
            )
            existing = [restoredEntry] + demoted
            reviewChangesOverrides[path] = existing
        }
        #endif
        didWrite(recordAndMergeBacklinks(primary: [path: savedText], backlinks: backlinks))
    }

    func editorSnapshot(for rawPath: String, displaying body: String) -> PeerNoteEditSnapshot? {
        guard let path = notePath(rawPath), let expected = markdown[path] else { return nil }
        if let failed = failedDrafts[path],
           NoteDocument(failed.markdown).body.utf16.elementsEqual(body.utf16) {
            return failed.editorBase
        }
        guard NoteDocument(expected).body.utf16.elementsEqual(body.utf16) else { return nil }
        if let snapshot = editorSnapshots[path], snapshot.markdown.utf16.elementsEqual(expected.utf16) {
            return snapshot
        }
        guard let snapshot = try? notes.noteEditSnapshot(path: path),
              snapshot.markdown.utf16.elementsEqual(expected.utf16) else { return nil }
        editorSnapshots[path] = snapshot
        return snapshot
    }

    func editorSource(for rawPath: String, snapshot: PeerNoteEditSnapshot, displaying body: String) -> String? {
        if NoteDocument(snapshot.markdown).body.utf16.elementsEqual(body.utf16) {
            return snapshot.markdown
        }
        guard let path = notePath(rawPath), let failed = failedDrafts[path],
              failed.editorBase?.base === snapshot.base,
              NoteDocument(failed.markdown).body.utf16.elementsEqual(body.utf16) else { return nil }
        return failed.markdown
    }

    private func recordAndMergeBacklinks(
        primary: [String: String],
        backlinks: [PeerNoteWrite]
    ) -> [String: String] {
        var merged = primary
        for note in backlinks {
            folderWatcher?.recordLocalWrite(relativePath: note.path, expectedByteCount: note.markdown.utf8.count)
            merged[note.path] = note.markdown
        }
        return merged
    }

    func applyEditorEdit(_ rawPath: String, from snapshot: PeerNoteEditSnapshot, markdown newText: String) {
        guard let path = notePath(rawPath) else { return }
        do {
            try beforeSave?(newText)
            let result = try notes.applyNoteEdit(path: path, snapshot: snapshot, markdown: newText)
            let saved = result.snapshot
            folderWatcher?.recordLocalWrite(relativePath: path, expectedByteCount: saved.markdown.utf8.count)
            didWrite(recordAndMergeBacklinks(primary: [path: saved.markdown], backlinks: result.updatedBacklinks))
            editorSnapshots[path] = saved
        } catch {
            didFail(error, path: path, draft: newText, editorBase: snapshot)
        }
    }

    @discardableResult
    func persistNote(
        atStoragePath path: String,
        markdown newText: String,
        nudgeSync: Bool = false
    ) throws -> String {
        try beforeSave?(newText)
        let backlinks = try notes.saveNote(path: path, markdown: newText)
        MainThreadHitchWatchdog.shared.recordBreadcrumb(
            category: "save",
            detail: "Saved \(URL(fileURLWithPath: path).lastPathComponent)"
        )
        folderWatcher?.recordLocalWrite(relativePath: path, expectedByteCount: newText.utf8.count)
        let savedText = resolvedSavedText(for: path, fallback: newText)
        didWrite(recordAndMergeBacklinks(primary: [path: savedText], backlinks: backlinks))
        if nudgeSync {
            notes.nudgeSync()
        }
        return savedText
    }

    func edit(_ rawPath: String, text newText: String) {
        guard let path = notePath(rawPath) else { return }
        guard markdown[path] != newText || failedDrafts[path] != nil else { return }
        if let retryLink = failedLinkSaves[path] {
            failedDrafts[path] = FailedDraft(markdown: newText, editorBase: nil)
            retryLink(newText)
            return
        }
        do {
            try persistNote(atStoragePath: path, markdown: newText, nudgeSync: false)
        } catch {
            didFail(error, path: path, draft: newText)
        }
    }

    @discardableResult
    func markNoteSaved(_ rawPath: String) -> Bool {
        guard let path = notePath(rawPath), markdown[path] != nil else { return false }
        do {
            try notes.markNoteSaved(path: path)
            return true
        } catch {
            Self.logger.error("markNoteSaved failed for \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func resolvedSavedText(for path: String, fallback: String) -> String {
        let fileURL = markdownFolderURL.appendingPathComponent(path, isDirectory: false)
        return (try? String(contentsOf: fileURL, encoding: .utf8)) ?? fallback
    }

    struct LinkedNoteDeletion: Sendable {
        let path: String
        let base: PeerNoteEditSnapshot
    }

    func solelyLinkedNotes(from source: String) async -> Set<String> {
        let notes = notes
        return await Task.detached(priority: .utility) {
            Set((try? notes.solelyLinkedNotes(source: source)) ?? [])
        }.value
    }

    /// Returns `true` when at least one live, unarchived note exists at or beneath `logicalPath`.
    func hasLiveLogicalPath(_ logicalPath: CanonicalLogicalPath) -> Bool {
        if logicalPath.isRoot {
            return index.entries.contains { !$0.isArchived }
        }
        return index.entries.contains { entry in
            !entry.isArchived
                && pathCatalog.canonicalLogicalPath(forStorage: entry.path).isEqualOrDescendant(of: logicalPath)
        }
    }

    /// Computes the exact non-root logical paths (including any emptied ancestor directories)
    /// from `candidates` that no longer have any live, unarchived note in this workspace.
    private func deadLogicalPaths(from candidates: [CanonicalLogicalPath]) -> [CanonicalLogicalPath] {
        var expanded = Set<CanonicalLogicalPath>()
        for path in candidates where !path.isRoot {
            expanded.insert(path)
            for ancestor in path.ancestors where !ancestor.isRoot {
                expanded.insert(ancestor)
            }
        }
        return expanded.filter { !hasLiveLogicalPath($0) }
    }

    func linkedNoteDeletion(for target: String) -> LinkedNoteDeletion? {
        guard failedDrafts.isEmpty,
              let base = try? notes.noteEditSnapshot(path: target) else { return nil }
        return LinkedNoteDeletion(path: target, base: base)
    }

    func deleteLinkedNote(
        _ target: LinkedNoteDeletion, from source: String, base: PeerNoteEditSnapshot, body: String
    ) async throws -> String? {
        guard failedDrafts.isEmpty else { return nil }
        let removedLogicalPath = pathCatalog.canonicalLogicalPath(forStorage: target.path)
        let updated = NoteDocument(base.markdown).replacingBody(with: body)
        try beforeSave?(updated)
        let notes = notes
        let saved = try await Task.detached(priority: .userInitiated) { () throws -> String? in
            guard try notes.deleteLinkedNote(
                source: source,
                sourceBase: base,
                updatedSource: updated,
                target: target.path,
                targetBase: target.base
            ) else { return nil }
            return (try? notes.noteEditSnapshot(path: source))?.markdown ?? updated
        }.value
        guard let saved else { return nil }

        localWriteGeneration &+= 1
        folderWatcher?.recordLocalWrite(relativePath: source, expectedByteCount: saved.utf8.count)
        didSave?()
        do {
            try await reloadAsync()
            let dead = deadLogicalPaths(from: [removedLogicalPath])
            if !dead.isEmpty {
                notifyChangeObservers(.logicalPathsRemoved(dead))
            }
            return NoteDocument(markdown[source] ?? saved).body
        } catch {
            scheduleReconcileFolder(forceReload: true, notifyExternalEdit: false)
            return NoteDocument(saved).body
        }
    }

    func canDeletePath(_ path: String) -> Bool {
        exists(path) || pluginHost.mountPoint(at: path) != nil
    }

    func softDelete(_ rawPath: String) throws {
        try softDelete([rawPath])
    }

    func softDelete(_ rawPaths: [String]) throws {
        var resolved: [(path: String, saved: String)] = []
        var seen = Set<String>()
        var mountsToRemove: [PluginMountPoint] = []
        var seenMountIDs = Set<String>()
        for rawPath in rawPaths {
            if let path = notePath(rawPath), let saved = markdown[path] {
                guard seen.insert(path).inserted else { continue }
                guard failedDrafts[path] == nil else { throw NotesFolderError.unsavedDraft }
                resolved.append((path, saved))
                continue
            }
            if let mount = pluginHost.mountPoint(at: rawPath),
               seenMountIDs.insert(mount.mountID).inserted {
                mountsToRemove.append(mount)
            }
        }
        guard !resolved.isEmpty || !mountsToRemove.isEmpty else { return }
        var removedLogicalPaths = resolved.map { pathCatalog.canonicalLogicalPath(forStorage: $0.path) }

        if !mountsToRemove.isEmpty {
            for mount in mountsToRemove {
                try pluginHost.removeMount(id: mount.mountID)
                removedLogicalPaths.append(CanonicalLogicalPath(mount.logicalPath))
            }
        }

        if resolved.isEmpty {
            directoryTopologyRevision += 1
            pinnedViewSummariesTick += 1
            bumpRevisionTick(notifyUI: true)
            didSave?()
            let dead = deadLogicalPaths(from: removedLogicalPaths)
            if !dead.isEmpty {
                notifyChangeObservers(.logicalPathsRemoved(dead))
            }
            notifyChangeObservers(.contentChanged)
            return
        }

        // Catalog tombstones remove the live paths and unreferenced companion assets.
        try notes.deleteNotesWithAssets(paths: resolved.map(\.path))
        if let updatedAssets = try? notes.listAssets() {
            var nextMetas: [String: PeerAssetMeta] = [:]
            for asset in updatedAssets {
                nextMetas[asset.path.lowercased()] = asset
            }
            var assetsRemoved = false
            for (lower, prev) in assetMetasByLowerPath where nextMetas[lower] == nil {
                WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: prev.path))
                assetsRemoved = true
            }
            if assetsRemoved {
                assetMetasByLowerPath = nextMetas
                folderIconAssetByDirectory = (try? notes.folderIconAssets()) ?? folderIconAssetByDirectory
                cachedNoteIconsAssetTick = -1
                assetRevisionTick += 1
            }
        }
        for item in resolved {
            markdown.removeValue(forKey: item.path)
            createdAtByPath.removeValue(forKey: item.path)
            modifiedAtByPath.removeValue(forKey: item.path)
            pathMetadata.removePath(item.path)
            sidebarSignatureByPath.removeValue(forKey: item.path)
            pendingPaths.remove(item.path)
            sessionDraftInitialMarkdownByLowerPath.removeValue(forKey: item.path.lowercased())
            latestNoteFingerprints.removeValue(forKey: item.path.lowercased())
        }
        let syncSnapshot = notes.syncSnapshot()
        let nextUnseen = seenStore.reconcile(
            notes: Array(latestNoteFingerprints.values),
            isInitialSyncComplete: syncSnapshot.isInitialSyncComplete,
            isDownloadingMissing: syncSnapshot.isDownloadingMissing
        )
        if unseenPaths != nextUnseen {
            unseenPaths = nextUnseen
        }
        let deletedView = resolved.contains { NoteDocument($0.saved).isView }
        paths = markdown.keys.sorted()
        let resolvedStart = (try? notes.resolvedStartPagePath()) ?? nil
        if resolvedStartPageStoragePath != resolvedStart {
            resolvedStartPageStoragePath = resolvedStart
        }
        sidebarSignatureByPath.removeAll(keepingCapacity: true)
        sidebarRevisionTick += 1
        todosRevisionTick += 1
        if deletedView {
            viewsDefinitionRevisionTick += 1
        }
        directoryTopologyRevision += 1
        linkMetadataTick += 1
        pinnedViewSummariesTick += 1
        bumpRevisionTick(notifyUI: true)
        notifyMetadataIndexChanged()
        didSave?()
        let dead = deadLogicalPaths(from: removedLogicalPaths)
        if !dead.isEmpty {
            notifyChangeObservers(.logicalPathsRemoved(dead))
        }
        notifyChangeObservers(.contentChanged)
    }

    private static func touchesViewDefinition(previous: String?, next: String) -> Bool {
        (previous.map { NoteDocument($0).isView } ?? false) || NoteDocument(next).isView
    }

    private func didFail(_ error: Error, path: String, draft: String, editorBase: PeerNoteEditSnapshot? = nil) {
        let previousText = failedDrafts[path]?.markdown ?? markdown[path]
        let oldSig = previousText.map {
            sidebarSignatureByPath[path]
                ?? WorkspaceSidebarTree.sidebarSignature(forPath: path, markdown: $0, pathCatalog: pathCatalog)
        }
        let newSig = WorkspaceSidebarTree.sidebarSignature(forPath: path, markdown: draft, pathCatalog: pathCatalog)
        let topologyChanged = newSig.changesTopology(from: oldSig)
        failedDrafts[path] = FailedDraft(markdown: draft, editorBase: editorBase)
        sidebarSignatureByPath.removeValue(forKey: path)
        sidebarRevisionTick += 1
        todosRevisionTick += 1
        if Self.touchesViewDefinition(previous: previousText, next: draft) {
            viewsDefinitionRevisionTick += 1
        }
        if topologyChanged {
            directoryTopologyRevision += 1
        }
        linkMetadataTick += 1
        pinnedViewSummariesTick += 1
        bumpRevisionTick(notifyUI: true)
        notifyMetadataIndexChanged()
    }

    private func didWrite(_ updates: [String: String]) {
        localWriteGeneration &+= 1
        let prior = Dictionary(uniqueKeysWithValues: updates.keys.compactMap { path in
            markdown[path].map { (path, $0) }
        })
        guard let refresh = try? notes.refreshWrittenNotes(paths: Array(updates.keys), previous: prior) else {
            // Recover from a concurrently moved/deleted note or a transient checkpoint read failure.
            try? reload()
            return
        }
        var sidebarChanged = false
        var topologyChanged = false
        var frontmatterChanged = false
        var todosChanged = false
        var viewsMetadataChanged = false
        var pinnedBodyOrUpdatedAtViewAffected = false
        var viewsDefinitionChanged = false
        for note in refresh.notes {
            let path = note.path
            let text = note.markdown
            let updatedAt = note.updatedAtMs > 0 ? Date(timeIntervalSince1970: Double(note.updatedAtMs) / 1_000) : nil
            let previousText = failedDrafts[path]?.markdown ?? markdown[path]
            let newSig = WorkspaceSidebarTree.sidebarSignature(
                forPath: path,
                markdown: text,
                pathCatalog: pathCatalog
            )
            let oldSig: WorkspaceSidebarTree.SidebarSignature?
            if let previousText {
                oldSig = sidebarSignatureByPath[path]
                    ?? WorkspaceSidebarTree.sidebarSignature(
                        forPath: path,
                        markdown: previousText,
                        pathCatalog: pathCatalog
                    )
            } else {
                oldSig = nil
            }
            if !viewsDefinitionChanged && Self.touchesViewDefinition(previous: previousText, next: text) {
                viewsDefinitionChanged = true
            }
            if !sidebarChanged {
                if oldSig == nil || oldSig != newSig {
                    sidebarChanged = true
                }
            }
            if newSig.changesTopology(from: oldSig) {
                topologyChanged = true
            }
            if !todosChanged {
                let checklistLinesChanged: Bool
                if (oldSig?.hasChecklistItems ?? false) || newSig.hasChecklistItems {
                    checklistLinesChanged = Self.checklistLinesSignature(for: previousText) != Self.checklistLinesSignature(for: text)
                } else {
                    checklistLinesChanged = false
                }
                if checklistLinesChanged
                    || Self.todoFrontmatterSignature(for: previousText) != Self.todoFrontmatterSignature(for: text) {
                    todosChanged = true
                }
            }
            if !sidebarChanged && (!frontmatterChanged || (!viewsMetadataChanged && !todosChanged)) {
                if let previousText {
                    let prevDoc = NoteDocument(previousText)
                    let nextDoc = NoteDocument(text)
                    if prevDoc.propertiesSource != nextDoc.propertiesSource {
                        frontmatterChanged = true
                        viewsMetadataChanged = true
                    } else if !viewsMetadataChanged && !todosChanged {
                        if WorkspaceHashtags.extract(from: prevDoc.body) != WorkspaceHashtags.extract(from: nextDoc.body) {
                            viewsMetadataChanged = true
                        } else if roster != nil,
                                  (prevDoc.body.contains("@") || nextDoc.body.contains("@")) {
                            let placeholder = WorkspaceEntrySummary(
                                path: path, title: "", preview: "", updatedAt: updatedAt ?? .distantPast,
                                tags: [],
                                documentKind: .note,
                                directoryLabel: "", icon: nil, isPinned: false
                            )
                            let prevMentions = WorkspacePageFilterMetadata.extract(summary: placeholder, document: prevDoc, roster: roster).allMentionedMemberIDs
                            let nextMentions = WorkspacePageFilterMetadata.extract(summary: placeholder, document: nextDoc, roster: roster).allMentionedMemberIDs
                            if prevMentions != nextMentions {
                                viewsMetadataChanged = true
                            }
                        }
                    }
                } else {
                    frontmatterChanged = true
                    viewsMetadataChanged = true
                }
            }
            if !viewsMetadataChanged && !pinnedBodyOrUpdatedAtViewAffected && !sidebarChanged && !todosChanged {
                if hasPinnedViewDependingOnBodyOrUpdatedAt() {
                    pinnedBodyOrUpdatedAtViewAffected = true
                }
            }
            if !todosChanged && (sidebarChanged || viewsMetadataChanged)
                && ((oldSig?.hasChecklistItems ?? false) || newSig.hasChecklistItems) {
                todosChanged = true
            }
            sidebarSignatureByPath[path] = newSig
            markdown[path] = text
            resolvedPropertyRows[path] = note.resolvedProperties
            let createdAt = note.createdAtMs > 0 ? Date(timeIntervalSince1970: Double(note.createdAtMs) / 1_000) : nil
            createdAtByPath[path] = createdAt
            modifiedAtByPath[path] = updatedAt
            pathMetadata.update(
                path: path,
                source: .loro,
                fields: PathMetadataStore.loroFields(
                    createdAt: createdAt,
                    createdByID: note.createdById.flatMap(UUID.init(uuidString:)),
                    createdByName: note.createdByName,
                    updatedAt: updatedAt,
                    updatedByID: note.updatedById.flatMap(UUID.init(uuidString:)),
                    updatedByName: note.updatedByName
                )
            )
            failedDrafts.removeValue(forKey: path)
            editorSnapshots[path] = PeerNoteEditSnapshot(base: note.editBase, markdown: note.markdown)
            failedLinkSaves.removeValue(forKey: path)
            if note.pending {
                if !pendingPaths.contains(path) { pendingPaths.insert(path) }
            } else if pendingPaths.contains(path) {
                pendingPaths.remove(path)
            }
            if !sidebarChanged {
                let writtenScope = LayeredSettingsResolver.scopePath(forNotePath: path, in: pathCatalog)
                let ancestors = LayeredSettingsResolver.ancestors(of: writtenScope).dropLast()
                for ancestor in ancestors {
                    let sortSpec = folderSort(forScopePath: ancestor)
                    if frontmatterChanged && sortSpec.clauses.contains(where: { $0.key.isCustomProperty }) {
                        sidebarChanged = true
                        break
                    }
                    if let updatedAt, sortSpec.clauses.contains(where: { $0.key == .updatedAt }),
                       sidebarOrderWouldChangeForUpdatedAt(
                           ancestorScope: ancestor,
                           writtenPath: path,
                           writtenScope: writtenScope,
                           sortSpec: sortSpec,
                           newUpdatedAt: updatedAt
                       ) {
                        sidebarChanged = true
                        break
                    }
                }
            }
        }
        let pathsChanged = (paths.count != markdown.count)
        if pathsChanged {
            paths = markdown.keys.sorted()
            sidebarSignatureByPath.removeAll(keepingCapacity: true)
            sidebarChanged = true
            topologyChanged = true
        }
        if sidebarChanged {
            sidebarRevisionTick += 1
        }
        if let visibility = refresh.visibility {
            archiveAncestors = visibility.archiveAncestors
            activeFilePaths = Set(visibility.activePaths)
            topologyChanged = true
        }
        if topologyChanged { directoryTopologyRevision += 1 }
        let metadataChanged = sidebarChanged || frontmatterChanged || topologyChanged
        if metadataChanged {
            linkMetadataTick += 1
        }
        if todosChanged {
            todosRevisionTick += 1
        }
        if viewsDefinitionChanged {
            viewsDefinitionRevisionTick += 1
        }
        if sidebarChanged || todosChanged || viewsMetadataChanged || pinnedBodyOrUpdatedAtViewAffected {
            pinnedViewSummariesTick += 1
            if sidebarChanged || todosChanged {
                refreshDebouncedPinnedViewSummariesImmediately()
            } else {
                scheduleDebouncedPinnedViewSummariesRefresh()
            }
        }
        let uiAffected = sidebarChanged || topologyChanged || frontmatterChanged
            || todosChanged || viewsMetadataChanged || viewsDefinitionChanged || pathsChanged
        bumpRevisionTick(notifyUI: uiAffected)
        if !uiAffected {
            plainProseEditSubject.send(Set(refresh.notes.map(\.path)))
        }
        if metadataChanged {
            notifyMetadataIndexChanged()
        }
        didSave?()
        notifyChangeObservers(.contentChanged)
    }

    func retrySave(_ rawPath: String) {
        guard let path = notePath(rawPath),
              let draft = failedDrafts[path] else { return }
        if let base = draft.editorBase {
            applyEditorEdit(path, from: base, markdown: draft.markdown)
        } else {
            edit(path, text: draft.markdown)
        }
    }

    /// Returns canonical logical folder paths (`"/"` plus all existing folder scopes) for capture pickers.
    func logicalFolderPaths() -> [String] {
        var seen: Set<String> = ["/"]
        var result: [String] = ["/"]
        for storagePath in paths {
            let logical = pathCatalog.logicalPath(forStorage: storagePath)
            let canonical = CanonicalLogicalPath(logical)
            for ancestor in canonical.ancestors {
                let display = pathCatalog.displayLogicalPath(for: ancestor)
                if seen.insert(ancestor.rawValue).inserted {
                    result.append(display)
                }
            }
            if pathCatalog.isFolderReadme(forStorage: storagePath), !canonical.isRoot {
                if seen.insert(canonical.rawValue).inserted {
                    result.append(logical)
                }
            }
        }
        return result.sorted { lhs, rhs in
            if lhs == "/" { return true }
            if rhs == "/" { return false }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    /// Single-commit throwing ingestion for out-of-process captures.
    /// Resolves `inLogicalFolder` through `LogicalPathCatalog`, streams attachments via
    /// `importAttachmentThrowing`, and commits the note once with `nudgeSync: true`.
    @discardableResult
    func ingestCapturedNote(
        inLogicalFolder logicalFolder: String,
        title: String,
        attachments: [(fileURL: URL, originalFilename: String)],
        buildMarkdown: (_ importedAttachmentMarkdown: [String]) throws -> String
    ) throws -> String {
        let scope = CanonicalLogicalPath(logicalFolder)
        let directory = pathCatalog.storageDirectory(for: scope) ?? scope.relativeDirectoryPath
        let slug = WorkspacePath.slugify(title.isEmpty ? "note" : title)
        let candidate = availablePath(inDirectory: directory, slug: slug)

        var importedMarkdowns: [String] = []
        importedMarkdowns.reserveCapacity(attachments.count)
        for attachment in attachments {
            let imported = try importAttachmentThrowing(
                fromFileURL: attachment.fileURL,
                originalFilename: attachment.originalFilename,
                forNotePath: candidate
            )
            importedMarkdowns.append(imported.markdown)
        }

        let markdown = try buildMarkdown(importedMarkdowns)
        try persistNote(atStoragePath: candidate, markdown: markdown, nudgeSync: true)
        return pathCatalog.logicalPath(forStorage: candidate)
    }

    @discardableResult
    func createNote(inDirectory directory: String = "", title: String = "", body: String? = nil) -> String {
        let slug = WorkspacePath.slugify(title.isEmpty ? "note" : title)
        let candidate = availablePath(inDirectory: directory, slug: slug)
        let initial = body ?? (title.isEmpty ? "" : "# \(title)\n")
        edit(candidate, text: initial)
        return candidate
    }

    @discardableResult
    func createNote(atLogicalPath rawLogicalPath: String, content: String) throws -> String {
        switch pathCatalog.resolveForWrite(logicalPath: rawLogicalPath) {
        case .existing:
            throw WorkspaceWriteError.noteAlreadyExists(rawLogicalPath)
        case .storageCollision(_, let ownerLogicalPath, _):
            throw WorkspaceWriteError.noteAlreadyExists(ownerLogicalPath)
        case .invalidPath(let detail):
            throw WorkspaceWriteError.invalidPath(detail)
        case .create(let storagePath):
            try persistNote(atStoragePath: storagePath, markdown: content, nudgeSync: true)
            return pathCatalog.logicalPath(forStorage: storagePath)
        }
    }

    @discardableResult
    func createContact(
        name: String,
        phone: String = "",
        email: String = "",
        role: String = "",
        address: String = "",
        notes bodyNotes: String = "",
        inDirectory directory: String = "contacts"
    ) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmedName.isEmpty ? "New Contact" : trimmedName
        let candidate = availablePath(inDirectory: directory, slug: WorkspacePath.slugify(effectiveName))
        var body = "# \(effectiveName)\n"
        let trimmedNotes = bodyNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            body += "\n\(trimmedNotes)\n"
        }
        var content = body
        if let withType = try? NoteDocument(content).settingType("contact") {
            content = withType
        }
        let normalizedAddress = ContactImportMapper.singleLineAddress(address)
        let fields: [(String, String)] = [
            ("phone", phone.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("email", email.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("role", role.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("address", normalizedAddress),
        ]
        for (key, value) in fields where !value.isEmpty {
            if let updated = try? NoteDocument(content).settingProperty(key: key, value: value) {
                content = updated
            }
        }
        edit(candidate, text: content)
        return candidate
    }

    func availablePath(inDirectory directory: String, slug: String) -> String {
        WorkspacePath.availableNotePath(inDirectory: directory, slug: slug, existingPaths: paths)
    }

    func proposedSubNotePath(for draft: PendingSubNote) -> String {
        WorkspacePath.proposeChildPath(
            for: draft.title,
            from: draft.parentPath,
            existingPaths: Set(paths).union(failedDrafts.keys),
            in: pathCatalog
        )
    }

    func pendingSubNote(for item: WorkspaceTodoItem) -> PendingSubNote? {
        guard let path = notePath(item.pagePath), exists(path) else { return nil }
        let doc = NoteDocument(text(for: path))
        let blocks = MarkdownBlocks.parse(doc.body)
        let matched = blocks.first(where: {
            $0.isChecklist && $0.rawRange.location == item.lineLocation && $0.rawText == item.rawLineText
        }) ?? blocks.first(where: {
            $0.isChecklist && $0.rawText == item.rawLineText
        })
        guard let block = matched, block.linkTarget == nil else { return nil }
        let draft = PendingSubNote(parentPath: path, block: block)
        return draft.title.isEmpty ? nil : draft
    }

    @discardableResult
    func appendChecklistItem(toPage rawPath: String, text rawText: String) -> Bool {
        let trimmed = rawText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let path = notePath(rawPath),
              exists(path),
              !folderUnavailable,
              !didFailSave(path) else {
            return false
        }
        let source = self.text(for: path)
        let doc = NoteDocument(source)

        let blocks = MarkdownBlocks.parse(doc.body)
        let newLine = "- [ ] \(trimmed)"
        let updatedBody: String
        if let lastChecklistIndex = blocks.lastIndex(where: \.isChecklist) {
            let structure = MarkdownBlocks.ListStructure(blocks: blocks)
            let endBlock = blocks[structure.end(of: lastChecklistIndex)]
            let insertionPoint = NSMaxRange(endBlock.rawRange)
            updatedBody = (doc.body as NSString).replacingCharacters(
                in: NSRange(location: insertionPoint, length: 0),
                with: "\n\(newLine)"
            )
        } else if doc.body.isEmpty {
            updatedBody = newLine
        } else if doc.body.hasSuffix("\n") {
            updatedBody = doc.body + newLine + "\n"
        } else {
            updatedBody = doc.body + "\n" + newLine
        }

        let updated = doc.replacingBody(with: updatedBody)
        edit(path, text: updated)
        return !didFailSave(path)
    }

    func promotePendingSubNote(
        parentPath rawParent: String,
        block: MarkdownBlock,
        targetPath rawTarget: String,
        initialText: String
    ) {
        guard let parentPath = notePath(rawParent),
              let targetPath = notePath(rawTarget) else { return }

        let childContent = initialText
        let parentSource = text(for: parentPath)
        let parentDoc = NoteDocument(parentSource)
        let candidates = MarkdownBlocks.parse(parentDoc.body).filter {
            $0.isListItem && $0.linkTarget == nil && $0.rawText == block.rawText
        }
        let matchingBlock = candidates.first(where: { $0.rawRange == block.rawRange })
            ?? (candidates.count == 1 ? candidates.first : nil)
        guard let matchingBlock else {
            failedLinkSaves.removeValue(forKey: targetPath)
            edit(targetPath, text: childContent)
            return
        }
        let relLink = WorkspacePath.relativeLink(from: parentPath, to: targetPath)
        let updatedBody = MarkdownBlocks.promoteItemToLink(in: parentDoc.body, block: matchingBlock, relativeLink: relLink)
        let updatedParent = parentDoc.replacingBody(with: updatedBody)
        do {
            try beforeSave?(childContent)
            let backlinks = try notes.saveLinkedNote(parent: parentPath, parentMarkdown: updatedParent,
                                                     child: targetPath, childMarkdown: childContent)
            didWrite(recordAndMergeBacklinks(
                primary: [
                    targetPath: resolvedSavedText(for: targetPath, fallback: childContent),
                    parentPath: resolvedSavedText(for: parentPath, fallback: updatedParent),
                ],
                backlinks: backlinks
            ))
        } catch {
            didFail(error, path: targetPath, draft: childContent)
            failedLinkSaves[targetPath] = { [weak self] draft in
                self?.promotePendingSubNote(parentPath: parentPath, block: block,
                                            targetPath: targetPath, initialText: draft)
            }
        }
    }

    struct WorkspaceMoveResult: Equatable {
        let primaryNewPath: String
        let pathMapping: [String: String]
    }

    @discardableResult
    func moveNode(_ node: WorkspaceSidebarNode, toDirectory rawDestination: String) -> WorkspaceMoveResult? {
        guard WorkspaceSidebarTree.canMove(node: node, toDirectory: rawDestination) else { return nil }
        let destDir = rawDestination.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let sourceDir: String?
        let sourceNotePath: String
        if node.isDirectory {
            let trimmedDir = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmedDir.isEmpty else { return nil }
            sourceDir = trimmedDir
            sourceNotePath = node.notePath
        } else {
            guard let resolved = notePath(node.notePath), exists(resolved) else { return nil }
            sourceDir = nil
            sourceNotePath = resolved
        }

        let preMoveCatalog = pathCatalog
        let preMoveFingerprints = latestNoteFingerprints
        let preMoveUnseen = unseenPaths

        let moveResult: PeerWorkspaceMoveResult
        do {
            moveResult = try notes.moveNoteTree(
                sourceNotePath: sourceNotePath,
                sourceDir: sourceDir,
                isDirectory: node.isDirectory,
                destDir: destDir
            )
        } catch {
            return nil
        }

        let pathMapping = moveResult.noteMapping
        for oldPath in pathMapping.keys {
            failedDrafts.removeValue(forKey: oldPath)
            failedLinkSaves.removeValue(forKey: oldPath)
        }
        for (oldAsset, newAsset) in moveResult.assetMapping {
            WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: oldAsset))
            WorkspaceMedia.clearCache(for: WorkspaceMedia.cacheKey(namespace: cacheNamespace, assetPath: newAsset))
        }

        localWriteGeneration &+= 1
        try? reload()
        if let savedAfter = try? notes.localEditorSnapshot().notes {
            let fingerprintsAfter = savedAfter.map {
                SeenNoteFingerprint(
                    noteID: $0.noteId,
                    path: $0.path,
                    remoteVersion: $0.remoteVersion,
                    contentHash: $0.contentHash
                )
            }
            let byLowerAfter = Dictionary(
                fingerprintsAfter.map { ($0.path.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for (oldPath, newPath) in pathMapping {
                let lowerOld = oldPath.lowercased()
                let lowerNew = newPath.lowercased()
                if let newFP = byLowerAfter[lowerNew] {
                    seenStore.recordLocalMove(
                        oldNoteID: preMoveFingerprints[lowerOld]?.noteID,
                        wasUnseen: preMoveUnseen.contains(lowerOld),
                        newNote: newFP
                    )
                }
            }
            latestNoteFingerprints = byLowerAfter
            let nextUnseen = seenStore.unseenPaths(for: fingerprintsAfter)
            if unseenPaths != nextUnseen {
                unseenPaths = nextUnseen
            }
        }
        var logicalMapping: [CanonicalLogicalPath: CanonicalLogicalPath] = [:]
        for (oldStorage, newStorage) in pathMapping {
            let oldLogical = preMoveCatalog.canonicalLogicalPath(forStorage: oldStorage)
            let newLogical = pathCatalog.canonicalLogicalPath(forStorage: newStorage)
            if oldLogical != newLogical {
                logicalMapping[oldLogical] = newLogical
            }
        }
        if let sourceDir {
            let oldDirLogical = CanonicalLogicalPath(storageDirectory: sourceDir)
            if logicalMapping[oldDirLogical] == nil {
                let sourcePrefix = sourceDir + "/"
                let derivedNewDir: String? = pathMapping.compactMap { oldStorage, newStorage -> String? in
                    guard oldStorage.hasPrefix(sourcePrefix) else { return nil }
                    let relativeSuffix = String(oldStorage.dropFirst(sourceDir.count))
                    guard newStorage.hasSuffix(relativeSuffix) else { return nil }
                    let prefixLen = newStorage.count - relativeSuffix.count
                    guard prefixLen > 0 else { return nil }
                    return String(newStorage.prefix(prefixLen))
                }.first
                let folderLeaf = (sourceDir as NSString).lastPathComponent
                let fallbackNewDir = destDir.isEmpty ? folderLeaf : "\(destDir)/\(folderLeaf)"
                let newDirLogical = CanonicalLogicalPath(storageDirectory: derivedNewDir ?? fallbackNewDir)
                if oldDirLogical != newDirLogical {
                    logicalMapping[oldDirLogical] = newDirLogical
                }
            }
        }
        didSave?()
        notifyChangeObservers(.pathsMoved(storage: pathMapping, logical: logicalMapping))
        return WorkspaceMoveResult(primaryNewPath: moveResult.primaryNewPath, pathMapping: pathMapping)
    }

    struct TodoBranchEdit {
        let path: String
        let previous: String
        let updated: String
    }

    enum TodoBranchAction {
        case remove
        case move(to: WorkspaceTodoItem)
        case toggle
        case rename(String)
    }

    /// Toggles the canonical `checked` boolean property on a linked checklist item's target note.
    /// Returns `nil` when `target` is empty, unresolved, self-referential, or missing on disk.
    @discardableResult
    func toggleLinkedChecklistNote(
        target rawTarget: String?,
        from sourcePath: String,
        lineIsChecked: Bool
    ) -> TodoBranchEdit? {
        guard let rawTarget, !rawTarget.isEmpty,
              !folderUnavailable,
              let resolvedTarget = pathCatalog.resolveNoteLink(rawTarget, from: sourcePath),
              resolvedTarget != sourcePath,
              exists(resolvedTarget),
              !didFailSave(resolvedTarget) else { return nil }
        let before = text(for: resolvedTarget)
        let effectiveChecked = readCheckedProperty(markdown: before) ?? lineIsChecked
        let updated = setCheckedProperty(markdown: before, checked: !effectiveChecked)
        guard updated != before else { return nil }
        edit(resolvedTarget, text: updated)
        return TodoBranchEdit(path: resolvedTarget, previous: before, updated: updated)
    }

    func editTodoBranch(
        _ item: WorkspaceTodoItem,
        action: TodoBranchAction = .remove,
        expectedSource: String
    ) -> TodoBranchEdit? {
        let path = item.pagePath
        guard exists(path), !folderUnavailable, !didFailSave(path),
              text(for: path).utf16.elementsEqual(expectedSource.utf16) else { return nil }
        if case .toggle = action,
           let linkedEdit = toggleLinkedChecklistNote(
               target: item.linkTarget,
               from: path,
               lineIsChecked: item.isChecked
           ) {
            return linkedEdit
        }
        let doc = NoteDocument(expectedSource)
        let blocks = MarkdownBlocks.parse(doc.body)
        func locate(_ item: WorkspaceTodoItem) -> Int? {
            guard item.pagePath == path else { return nil }
            return blocks.firstIndex { $0.isChecklist && $0.rawRange.location == item.lineLocation && $0.rawText == item.rawLineText }
        }
        guard let from = locate(item) else { return nil }

        let body: String?
        switch action {
        case .toggle:
            body = MarkdownBlocks.toggleChecklist(in: doc.body, block: blocks[from])
        case .remove:
            body = MarkdownBlocks.editChecklistBranch(in: doc.body, blocks: blocks, from: from, to: nil)
        case .move(let target):
            guard let to = locate(target) else { return nil }
            body = MarkdownBlocks.editChecklistBranch(in: doc.body, blocks: blocks, from: from, to: to)
        case .rename(let newText):
            let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            body = MarkdownBlocks.replaceBlockContent(in: doc.body, block: blocks[from], newRawContent: trimmed)
        }
        guard let body, body != doc.body else { return nil }
        let updated = doc.replacingBody(with: body)
        edit(path, text: updated)
        return TodoBranchEdit(path: path, previous: expectedSource, updated: updated)
    }

    func retryTodoBranch(_ branch: TodoBranchEdit) -> Bool {
        guard !folderUnavailable,
              let original = markdown[branch.path], original.utf16.elementsEqual(branch.previous.utf16),
              let draft = failedDrafts[branch.path]?.markdown, draft.utf16.elementsEqual(branch.updated.utf16) else { return false }
        edit(branch.path, text: draft)
        return true
    }

    func undoTodoBranch(_ branch: TodoBranchEdit) -> Bool {
        guard exists(branch.path), !folderUnavailable, !didFailSave(branch.path),
              text(for: branch.path).utf16.elementsEqual(branch.updated.utf16) else { return false }
        edit(branch.path, text: branch.previous)
        return true
    }

    static func starterHomeMarkdown(groupName: String?) -> String {
        let heading = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (heading?.isEmpty == false) ? heading! : "Home"
        return "# \(title)\n"
    }

    func seedStarterHomeIfEmpty(groupName: String?) {
        guard paths.isEmpty else { return }
        let logical = (try? notes.startPage()) ?? startPageLogicalPath
        guard !logical.isEmpty else { return }
        let targetPath: String
        switch pathCatalog.resolveForWrite(logicalPath: logical) {
        case .existing(let path), .create(let path):
            targetPath = path
        default:
            return
        }
        edit(targetPath, text: Self.starterHomeMarkdown(groupName: groupName))
        try? notes.setStartPage(logicalPath: logical)
        let resolvedStart = (try? notes.resolvedStartPagePath()) ?? targetPath
        if resolvedStartPageStoragePath != resolvedStart {
            resolvedStartPageStoragePath = resolvedStart
        }
    }

    func startPageSelection() -> WorkspaceSidebarSelection? {
        if let path = resolvedStartPageStoragePath {
            return .note(path: path)
        }
        return nil
    }

    var defaultSelection: WorkspaceSidebarSelection {
        startPageSelection() ?? .empty
    }

    func setStartPage(logicalPath: String) throws {
        try notes.setStartPage(logicalPath: logicalPath)
        try reload()
    }

    // MARK: - File-Backed Views & Personal Pinning

    var currentPinPersonKey: String {
        roster?.currentMember?.id.uuidString ?? "local"
    }

    func isViewNote(_ path: String) -> Bool {
        linkMetadataEntry(forPath: path)?.isView ?? false
    }

    var allViews: [WorkspaceView] {
        linkMetadata.entries
            .filter { $0.isView && activeFilePaths.contains($0.path) }
            .compactMap { view(at: $0.path) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func resolveViewPath(_ rawPath: String) -> String? {
        if let direct = notePath(rawPath), exists(direct) {
            return direct
        }
        if let logical = pathCatalog.resolveStoragePath(forLogical: rawPath), exists(logical) {
            return logical
        }
        return nil
    }

    func viewDefinitionForInlineExecution(at path: String) -> WorkspaceView? {
        guard let storage = resolveViewPath(path) else { return nil }
        return try? ViewDocument.executionSourceView(path: storage, markdown: text(for: storage))
    }

    func view(at path: String) -> WorkspaceView? {
        guard let normalized = resolveViewPath(path) else { return nil }
        if parsedViewCacheRevisionTick != viewsDefinitionRevisionTick {
            parsedViewCacheRevisionTick = viewsDefinitionRevisionTick
            parsedViewCache.removeAll(keepingCapacity: true)
            resolvedViewCache.removeAll(keepingCapacity: true)
        }
        if let cached = parsedViewCache[normalized] {
            return cached
        }
        let parsed = ViewDocument.parse(path: normalized, markdown: text(for: normalized))
        parsedViewCache[normalized] = parsed
        return parsed
    }

    func resolveView(at path: String) -> ViewResolution? {
        guard let raw = view(at: path) else { return nil }
        if let resolved = resolvedViewCache[raw.id] { return resolved }
        let resolved: ViewResolution
        do {
            let view = try ViewDocument.executionView(
                path: raw.id,
                markdown: text(for: raw.id),
                directory: pathCatalog.containingDirectory(forStorage: raw.id)
            ) { basePath in
                guard let locator = try? WorkspacePath.bindFilterPath(
                    basePath, directory: pathCatalog.containingDirectory(forStorage: raw.id)
                ), let base = self.view(at: locator) else { return nil }
                return (base.id, text(for: base.id), pathCatalog.containingDirectory(forStorage: base.id))
            }
            try ViewEvaluator.validate(view, registry: propertyRegistry, unavailable: unavailablePropertyKeys)
            resolved = .resolved(view: view, basePath: view.extendsPath)
        } catch ViewQueryError.missingBase(_, let base) {
            resolved = .unresolvedBase(missingPath: base)
        } catch ViewQueryError.chainedBase(_, let base) {
            resolved = .chainedExtensionNotAllowed(basePath: base)
        } catch {
            resolved = .invalidDefinition(error.localizedDescription)
        }
        resolvedViewCache[raw.id] = resolved
        return resolved
    }

    func layout(id: WorkspaceLayoutID) -> WorkspaceLayoutDefinition {
        layouts.first(where: { $0.id == id })
            ?? layouts.first(where: { $0.id.isDefault })
            ?? .makeDefault()
    }

    var nextCustomLayoutOrder: UInt32 {
        (layouts.map(\.order).max() ?? 0) + 1
    }

    func upsertLayout(_ definition: WorkspaceLayoutDefinition) throws {
        let record = WorkspaceLayoutRecord(
            id: definition.id.rawValue,
            order: definition.order,
            name: definition.name,
            icon: definition.icon,
            rootPaths: definition.rootPaths,
            pinnedPaths: definition.pinnedPaths
        )
        try notes.upsertPersonLayout(layout: record)
        try reload()
    }

    func deleteLayout(id: WorkspaceLayoutID) throws {
        guard !id.isDefault else { return }
        try notes.deletePersonLayout(layoutId: id.rawValue)
        try reload()
        notifyChangeObservers(.layoutDeleted(id))
    }

    func addRootPath(_ rawScopePath: String, to layoutID: WorkspaceLayoutID) throws {
        guard !layoutID.isDefault,
              let normalized = WorkspaceLayoutScope.rootScopePath(from: rawScopePath) else {
            return
        }
        var target = layout(id: layoutID)
        guard !target.rootPaths.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return
        }
        target.rootPaths.append(normalized)
        try upsertLayout(target)
    }

    func pinnedPaths(for layoutID: WorkspaceLayoutID) -> [String] {
        let rawPaths = layout(id: layoutID).pinnedPaths
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawPaths {
            guard let canonical = notePath(raw) else { continue }
            let lower = canonical.lowercased()
            if seen.insert(lower).inserted {
                result.append(canonical)
            }
        }
        return result
    }

    private var allPinnedPathsAcrossLayouts: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for layout in layouts {
            for path in pinnedPaths(for: layout.id) where activeFilePaths.contains(path) {
                if seen.insert(path.lowercased()).inserted {
                    result.append(path)
                }
            }
        }
        return result
    }

    func pinnedEntries(for layoutID: WorkspaceLayoutID) -> [WorkspaceEntrySummary] {
        if cachedPinnedEntriesTick != sidebarRevisionTick {
            cachedPinnedEntriesPathsByLayout.removeAll()
            cachedPinnedEntriesByLayout.removeAll()
            cachedPinnedEntriesTick = sidebarRevisionTick
        }
        let currentPinned = pinnedPaths(for: layoutID).filter { activeFilePaths.contains($0) }
        if cachedPinnedEntriesPathsByLayout[layoutID] == currentPinned,
           let cached = cachedPinnedEntriesByLayout[layoutID] {
            return cached
        }
        let entries = currentPinned.compactMap { path -> WorkspaceEntrySummary? in
            guard let entry = linkMetadataEntry(forPath: path), !entry.isArchived else { return nil }
            return entry
        }
        cachedPinnedEntriesPathsByLayout[layoutID] = currentPinned
        cachedPinnedEntriesByLayout[layoutID] = entries
        return entries
    }

    func isPinned(path: String, in layoutID: WorkspaceLayoutID) -> Bool {
        let lower = path.lowercased()
        return pinnedPaths(for: layoutID).contains { $0.lowercased() == lower }
    }

    func setPinned(_ pinned: Bool, path rawPath: String, in layoutID: WorkspaceLayoutID) throws {
        guard let canonical = notePath(rawPath) ?? (exists(rawPath) ? rawPath : nil) else { return }
        try notes.setLayoutNotePinned(layoutId: layoutID.rawValue, path: canonical, pinned: pinned)
        try reload()
    }

    private func hasPinnedViewDependingOnBodyOrUpdatedAt() -> Bool {
        for pinnedPath in allPinnedPathsAcrossLayouts {
            guard isViewNote(pinnedPath),
                  let resolved = resolveView(at: pinnedPath)?.resolvedView else { continue }
            if resolved.filter.dependsOnBodyOrUpdatedAt {
                return true
            }
        }
        return false
    }

    var activeUnseenPaths: Set<String> {
        let currentUnseen = unseenPaths
        if cachedActiveUnseenTick == pinnedViewSummariesTick
            && cachedActiveUnseenSidebarTick == sidebarRevisionTick
            && cachedActiveUnseenSource == currentUnseen {
            return cachedActiveUnseenPaths
        }
        let filtered = currentUnseen.filter {
            !isArchived(path: $0) && (showHiddenPaths || !isHidden(notePath: $0))
        }
        cachedActiveUnseenTick = pinnedViewSummariesTick
        cachedActiveUnseenSidebarTick = sidebarRevisionTick
        cachedActiveUnseenSource = currentUnseen
        cachedActiveUnseenPaths = filtered
        return filtered
    }

    func isDirectlyArchived(path: String) -> Bool {
        linkMetadataEntry(forPath: path)?.isDirectlyArchived ?? false
    }

    func isArchived(path: String) -> Bool {
        linkMetadataEntry(forPath: path)?.isArchived ?? false
    }

    func archivedAncestorPath(for path: String) -> String? {
        linkMetadataEntry(forPath: path)?.archivedAncestorPath
    }

    func canArchive(path rawPath: String) -> Bool {
        guard let canonical = notePath(rawPath) ?? (exists(rawPath) ? rawPath : nil) else { return false }
        return exists(canonical)
    }

    func applyingPropertyMutations(
        _ mutations: [WorkspacePropertyMutation],
        to source: String,
        targetDescription: String = ""
    ) throws -> String {
        let pluginOwned = pluginHost.pluginOwnedPropertyKeys
        var working = source
        for mutation in mutations {
            let doc = NoteDocument(working)
            switch mutation {
            case .set(let key, let value, let propertyType, let renaming):
                guard doc.canEditProperties else {
                    throw WorkspaceWriteError.propertiesNotEditable(targetDescription)
                }
                let normalizedKey = PropertySchema.normalizeKey(key)
                if PropertySchema.isSystemKey(normalizedKey) || pluginOwned.contains(normalizedKey) {
                    throw WorkspaceWriteError.readOnlyPropertyKey(key)
                }
                if let renaming {
                    let normalizedRenaming = PropertySchema.normalizeKey(renaming)
                    if PropertySchema.isSystemKey(normalizedRenaming) || pluginOwned.contains(normalizedRenaming) {
                        throw WorkspaceWriteError.readOnlyPropertyKey(renaming)
                    }
                }
                let resolvedType = propertyType
                    ?? propertyRegistry.resolvedType(forKey: key, sampleRawValue: value ?? "")
                working = try doc.settingProperty(
                    key: key,
                    value: value,
                    propertyType: resolvedType,
                    renaming: renaming
                )

            case .upsert(let key, let value, let propertyType):
                guard doc.canEditProperties else {
                    throw WorkspaceWriteError.propertiesNotEditable(targetDescription)
                }
                let normalizedKey = PropertySchema.normalizeKey(key)
                if PropertySchema.isSystemKey(normalizedKey) || pluginOwned.contains(normalizedKey) {
                    throw WorkspaceWriteError.readOnlyPropertyKey(key)
                }
                let existingKey = existingPropertyKey(matching: key, in: doc)
                let targetKey = existingKey ?? key
                if let value {
                    let resolvedType = propertyType
                        ?? propertyRegistry.resolvedType(forKey: targetKey, sampleRawValue: value)
                    working = try doc.settingProperty(
                        key: targetKey,
                        value: value,
                        propertyType: resolvedType,
                        renaming: existingKey
                    )
                } else if let existingKey {
                    working = try doc.removingProperty(key: existingKey)
                }

            case .remove(let key):
                guard doc.canEditProperties else {
                    throw WorkspaceWriteError.propertiesNotEditable(targetDescription)
                }
                let normalizedKey = PropertySchema.normalizeKey(key)
                if PropertySchema.isSystemKey(normalizedKey) || pluginOwned.contains(normalizedKey) {
                    throw WorkspaceWriteError.readOnlyPropertyKey(key)
                }
                if let existingKey = existingPropertyKey(matching: key, in: doc) {
                    working = try doc.removingProperty(key: existingKey)
                }

            case .setIcon(let icon):
                working = try doc.settingIcon(icon)

            case .setArchived(let archived):
                working = try doc.settingArchived(archived)

            case .setTemplateVariables(let variables, replacing: let previous):
                guard doc.canEditProperties else {
                    throw WorkspaceWriteError.propertiesNotEditable(targetDescription)
                }
                working = try doc.settingTemplateVariables(variables, replacing: previous)
            }
        }
        return working
    }

    @discardableResult
    func updateNoteProperties(
        atStoragePath rawPath: String,
        mutations: [WorkspacePropertyMutation],
        nudgeSync: Bool = false
    ) throws -> Bool {
        let requestsArchive = mutations.contains {
            if case .setArchived(true) = $0 { return true }
            return false
        }
        guard let canonical = notePath(rawPath) ?? (exists(rawPath) ? rawPath : nil),
              exists(canonical) else {
            throw WorkspaceWriteError.noteNotFound(rawPath)
        }
        let original = text(for: canonical)
        let updated = try applyingPropertyMutations(
            mutations,
            to: original,
            targetDescription: canonical
        )
        guard updated != original else { return false }
        let archiveCandidates: [CanonicalLogicalPath]
        if requestsArchive {
            let targetLogical = pathCatalog.canonicalLogicalPath(forStorage: canonical)
            archiveCandidates = index.entries
                .filter { !$0.isArchived }
                .map { pathCatalog.canonicalLogicalPath(forStorage: $0.path) }
                .filter { $0.isEqualOrDescendant(of: targetLogical) }
        } else {
            archiveCandidates = []
        }
        try persistNote(atStoragePath: canonical, markdown: updated, nudgeSync: nudgeSync)
        if !archiveCandidates.isEmpty {
            let dead = deadLogicalPaths(from: archiveCandidates)
            if !dead.isEmpty {
                notifyChangeObservers(.logicalPathsRemoved(dead))
            }
        }
        return true
    }

    @discardableResult
    func setNoteProperty(
        atStoragePath rawPath: String,
        key: String,
        value: String?,
        propertyType: PropertyType? = nil,
        nudgeSync: Bool = false
    ) throws -> Bool {
        try updateNoteProperties(
            atStoragePath: rawPath,
            mutations: [.upsert(key: key, value: value, propertyType: propertyType)],
            nudgeSync: nudgeSync
        )
    }

    @discardableResult
    func removeNoteProperty(
        atStoragePath rawPath: String,
        key: String,
        nudgeSync: Bool = false
    ) throws -> Bool {
        try updateNoteProperties(
            atStoragePath: rawPath,
            mutations: [.remove(key: key)],
            nudgeSync: nudgeSync
        )
    }

    func setArchived(_ archived: Bool, path rawPath: String) throws {
        try updateNoteProperties(
            atStoragePath: rawPath,
            mutations: [.setArchived(archived)],
            nudgeSync: true
        )
    }

    func saveViewNote(_ view: WorkspaceView, at rawPath: String) throws {
        guard let path = resolveViewPath(rawPath) ?? notePath(rawPath) else {
            throw WorkspaceWriteError.invalidPath("Invalid view path '\(rawPath)'")
        }
        let existing = exists(path) ? text(for: path) : nil
        var copy = view
        copy.id = path
        let serialized = ViewDocument.serialize(copy, existingMarkdown: existing)
        try persistNote(atStoragePath: path, markdown: serialized, nudgeSync: true)
    }

    @discardableResult
    func createViewNote(
        _ view: WorkspaceView,
        folder: String = "views",
        pinForMe: Bool = false,
        pinLayoutID: WorkspaceLayoutID = .default
    ) throws -> String {
        let baseSlug = WorkspacePath.slugify(view.title.isEmpty ? "view" : view.title)
        let cleanFolder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let prefix = cleanFolder.isEmpty ? "" : "\(cleanFolder)/"
        var candidate = "\(prefix)\(baseSlug).md"
        var suffix = 2
        while exists(candidate) {
            candidate = "\(prefix)\(baseSlug)-\(suffix).md"
            suffix += 1
        }
        try saveViewNote(view, at: candidate)
        if pinForMe {
            try? setPinned(true, path: candidate, in: pinLayoutID)
        }
        return candidate
    }

    func deleteViewNote(at rawPath: String) throws {
        guard let path = notePath(rawPath) else { return }
        let logicalPath = pathCatalog.canonicalLogicalPath(forStorage: path)
        try notes.applyWorkspaceChanges(writes: [], deletes: [path])
        try reload()
        let dead = deadLogicalPaths(from: [logicalPath])
        if !dead.isEmpty {
            notifyChangeObservers(.logicalPathsRemoved(dead))
        }
    }

    func seedDefaultViewNotesIfNeeded() {
        let root = LayeredSettingsResolver.rootSharedNode(in: sharedPathSettings).node
        guard !root.defaultViewsSeeded else { return }
        let hasAnyView = index.entries.contains(where: \.isView)
        if !hasAnyView {
            for view in WorkspaceView.defaultHouseholdViews {
                if !exists(view.id) {
                    let markdown = ViewDocument.serialize(view)
                    try? notes.saveNote(path: view.id, markdown: markdown)
                }
            }
        }
        let update = LayeredSettingsResolver.updatedRootNodeMarkingDefaultViewsSeeded(shared: sharedPathSettings)
        try? notes.setPathSettings(
            path: update.directoryPath,
            settingsJson: update.node.jsonString()
        )
        try? reload()
    }

    var currentMemberMatchNames: Set<String> {
        var names: Set<String> = []
        if let roster, let current = roster.currentMember {
            names.insert(current.name)
            names.insert(current.reference(in: roster))
        }
        if let ref = currentMemberReference {
            names.insert(ref)
        }
        let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDisplay.isEmpty {
            names.insert(trimmedDisplay)
        }
        return names
    }

    struct ViewEvaluationKey: Equatable {
        fileprivate let filter: FilterGroup
        fileprivate let sort: SortSpec
        fileprivate let presentation: ViewPresentation
        fileprivate let board: KanbanBoardConfig?
        fileprivate let indexRevision: Int
        fileprivate let pathMetadataRevision: UInt64
        fileprivate let visibility: Bool
        fileprivate let roster: WorkspaceMentions.RosterSignature
        fileprivate let memberNames: Set<String>
        fileprivate let presenceRevision: Int
        fileprivate let unseen: Set<String>
        fileprivate let today: Date
        fileprivate let search: String
    }

    func viewEvaluationKey(for view: WorkspaceView, extraSearchText: String = "") -> ViewEvaluationKey {
        let needsBody = view.filter.dependsOnBodyOrUpdatedAt
            || view.sort.clauses.contains { $0.key == .updatedAt }
            || !extraSearchText.isEmpty
        let indexRevision: Int
        if needsBody {
            indexRevision = revisionTick
        } else if view.viewAs == .todos {
            indexRevision = todosRevisionTick
        } else {
            indexRevision = linkMetadataTick
        }
        return ViewEvaluationKey(
            filter: view.filter,
            sort: view.sort,
            presentation: view.viewAs,
            board: view.viewAs == .kanban ? view.effectiveKanbanConfig : nil,
            indexRevision: indexRevision,
            pathMetadataRevision: pathMetadataTick,
            visibility: showHiddenPaths,
            roster: WorkspaceMentions.RosterSignature(roster: roster),
            memberNames: currentMemberMatchNames,
            presenceRevision: groupPresenceTick,
            unseen: view.showUnreadIndicator ? unseenPaths : [],
            today: Calendar.current.startOfDay(for: Date()),
            search: extraSearchText
        )
    }

    func evaluateView(
        _ view: WorkspaceView,
        extraSearchText: String = "",
        now: Date = Date()
    ) -> ViewEvaluationResult {
        let context = ViewEvaluator.Context(
            index: index,
            textForPath: { self.text(for: $0) },
            currentMemberID: roster?.currentMember?.id,
            roster: roster,
            currentMemberNames: currentMemberMatchNames,
            unseenPaths: unseenPaths,
            presenceByPath: presenceByPath,
            propertyRegistry: propertyRegistry,
            now: now,
            includeHidden: showHiddenPaths,
            isScopeHidden: { self.isHidden(scopePath: $0) },
            livePropertiesByPath: liveQueryPropertiesByPath,
            unavailablePropertyKeys: unavailablePropertyKeys
        )
        return ViewEvaluator.evaluate(view: view, extraSearchText: extraSearchText, context: context)
    }

    enum KanbanMoveOutcome: Equatable {
        case moved
        case movedButMatchedEarlierColumn(actualColumnTitle: String)
        case missingCurrentUser
        case invalidColumn
        case failed(String)
    }

    func createKanbanCard(
        in view: WorkspaceView,
        column: KanbanColumn,
        title: String = "Untitled Card",
        description: String = ""
    ) throws -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = trimmedTitle.isEmpty ? "Untitled Card" : trimmedTitle
        let cleanDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaults = ViewCreationDefaults.compute(
            from: view,
            column: column,
            currentMemberReference: currentMemberReference
        )
        let baseSlug = WorkspacePath.slugify(cleanTitle.isEmpty ? "card" : cleanTitle)
        let cleanFolder = defaults.folderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let prefix = cleanFolder.isEmpty ? "" : "\(cleanFolder)/"
        var candidate = "\(prefix)\(baseSlug).md"
        var suffix = 2
        while exists(candidate) {
            candidate = "\(prefix)\(baseSlug)-\(suffix).md"
            suffix += 1
        }

        var working = "# \(cleanTitle)\n"
        var doc = NoteDocument(working)
        if let typeVal = defaults.type, !typeVal.isEmpty {
            working = (try? doc.settingType(typeVal)) ?? working
            doc = NoteDocument(working)
        }
        for (key, value) in defaults.properties {
            let propType = propertyRegistry.resolvedType(forKey: key, sampleRawValue: value)
            working = (try? doc.settingProperty(key: key, value: value, propertyType: propType)) ?? working
            doc = NoteDocument(working)
        }
        var bodySections: [String] = ["# \(cleanTitle)"]
        if !cleanDescription.isEmpty {
            bodySections.append(cleanDescription)
        }
        if !defaults.tags.isEmpty {
            bodySections.append(defaults.tags.map { "#\($0)" }.joined(separator: " "))
        }
        if bodySections.count > 1 {
            working = doc.replacingBody(with: bodySections.joined(separator: "\n\n") + "\n")
        }

        try persistNote(atStoragePath: candidate, markdown: working, nudgeSync: false)
        return candidate
    }

    @discardableResult
    func applyKanbanMove(
        path rawPath: String,
        to targetColumn: KanbanColumn,
        in view: WorkspaceView
    ) -> KanbanMoveOutcome {
        guard let path = notePath(rawPath), exists(path) else {
            return .failed("This note could not be found.")
        }
        let actions = targetColumn.extractWriteActions()
        guard !actions.isEmpty else {
            return .invalidColumn
        }
        let originalText = text(for: path)

        var workingText = originalText
        var targetDirectory: String?
        for action in actions {
            do {
                switch action {
                case .moveToDirectory(let dir):
                    if targetDirectory == nil {
                        targetDirectory = dir
                    }

                case .removeProperty(let key):
                    workingText = try applyingPropertyMutations(
                        [.remove(key: key)],
                        to: workingText,
                        targetDescription: path
                    )

                case .setProperty(let key, let raw):
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let propType = propertyRegistry.resolvedType(forKey: key, sampleRawValue: trimmed)
                    let finalValue: String
                    if propType == .entityMember,
                       let uuid = UUID(uuidString: trimmed),
                       let roster,
                       let member = roster.members.first(where: { $0.id == uuid }) {
                        finalValue = member.reference(in: roster)
                    } else {
                        finalValue = trimmed
                    }
                    workingText = try applyingPropertyMutations(
                        [.upsert(key: key, value: finalValue, propertyType: propType)],
                        to: workingText,
                        targetDescription: path
                    )

                case .setPropertyToCurrentUser(let key):
                    guard let ref = currentMemberReference, !ref.isEmpty else {
                        return .missingCurrentUser
                    }
                    workingText = try applyingPropertyMutations(
                        [.upsert(key: key, value: ref, propertyType: .entityMember)],
                        to: workingText,
                        targetDescription: path
                    )

                case .addTags(let tagsToAdd):
                    let existingTags = Set((index.entry(forPath: path)?.tags ?? []).map { $0.lowercased() })
                    let missing = tagsToAdd.filter { !existingTags.contains($0.lowercased()) }
                    if !missing.isEmpty {
                        let tagLine = missing.map { "#\($0)" }.joined(separator: " ")
                        if workingText.isEmpty {
                            workingText = tagLine + "\n"
                        } else if workingText.hasSuffix("\n") {
                            workingText += "\n" + tagLine + "\n"
                        } else {
                            workingText += "\n\n" + tagLine + "\n"
                        }
                    }
                }
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        if workingText != originalText {
            do {
                try persistNote(atStoragePath: path, markdown: workingText, nudgeSync: false)
            } catch {
                didFail(error, path: path, draft: workingText)
                return .failed(error.localizedDescription)
            }
        }

        var finalPath = path
        if let targetDirectory {
            let cleanDest = targetDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let currentLogical = index.pathCatalog.logicalPath(forStorage: path)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let alreadyUnderDest = !cleanDest.isEmpty && (
                currentLogical.caseInsensitiveCompare(cleanDest) == .orderedSame
                || currentLogical.lowercased().hasPrefix(cleanDest.lowercased() + "/")
            )
            if !cleanDest.isEmpty && !alreadyUnderDest {
                if let node = findSidebarNode(forNotePath: path, in: sidebarTree),
                   let moved = moveNode(node, toDirectory: cleanDest) {
                    finalPath = moved.primaryNewPath
                }
            }
        }

        let updatedResult = evaluateView(view)
        if let board = updatedResult.kanbanBoard,
           let actualBucket = board.buckets.first(where: { bucket in
               bucket.entries.contains { $0.path.caseInsensitiveCompare(finalPath) == .orderedSame }
           }),
           !actualBucket.isCatchAll,
           actualBucket.id != targetColumn.id {
            return .movedButMatchedEarlierColumn(actualColumnTitle: actualBucket.title)
        }

        return .moved
    }

    private func findSidebarNode(forNotePath targetPath: String, in nodes: [WorkspaceSidebarNode]) -> WorkspaceSidebarNode? {
        for node in nodes {
            if node.notePath.caseInsensitiveCompare(targetPath) == .orderedSame {
                return node
            }
            if let children = node.children,
               let found = findSidebarNode(forNotePath: targetPath, in: children) {
                return found
            }
        }
        return nil
    }

    @discardableResult
    func updateShortDescription(forPath rawPath: String, value: String?) -> Bool {
        let normalized = (value ?? "")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            return try setNoteProperty(
                atStoragePath: rawPath,
                key: "short-description",
                value: normalized.isEmpty ? nil : normalized
            )
        } catch {
            return false
        }
    }

    private func existingPropertyKey(matching key: String, in doc: NoteDocument) -> String? {
        doc.propertyKey(matching: key)
    }

    private struct PinnedViewSummariesFastKey: Equatable {
        let pinnedViewSummariesTick: Int
        let pinnedPaths: [String]
        let currentMemberID: UUID?
        let rosterSignature: WorkspaceMentions.RosterSignature
        let currentMemberNames: Set<String>
        let unseenPaths: Set<String>
        let todayStart: Date
        let showHiddenPaths: Bool
    }

    private var cachedPinnedViewSummariesFastKey: PinnedViewSummariesFastKey?
    private var cachedPinnedViewSummariesDict: [String: ViewSidebarSummary] = [:]
    private var debouncedPinnedViewSummariesDict: [String: ViewSidebarSummary]?
    private var debouncedPinnedViewSummariesPaths: [String] = []
    private var pendingPinnedViewSummariesTask: Task<Void, Never>?
    var pinnedViewSummariesDebounceMilliseconds: Int = 2500

    private static func checklistLinesSignature(for markdown: String?) -> [String] {
        guard let markdown, !markdown.isEmpty else { return [] }
        var lines: [String] = []
        var activeFence: Character? = nil
        var activeFenceCount = 0
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            if let first = trimmed.first, first == "`" || first == "~" {
                let runCount = trimmed.prefix(while: { $0 == first }).count
                if runCount >= 3 {
                    if let current = activeFence {
                        if current == first && runCount >= activeFenceCount {
                            activeFence = nil
                            activeFenceCount = 0
                        }
                    } else {
                        activeFence = first
                        activeFenceCount = runCount
                    }
                    continue
                }
            }
            guard activeFence == nil else { continue }
            guard let marker = trimmed.first, marker == "-" || marker == "*" || marker == "+" else { continue }
            let afterMarker = trimmed.dropFirst()
            guard let firstWS = afterMarker.first, firstWS == " " || firstWS == "\t" else { continue }
            let afterSpaces = afterMarker.drop(while: { $0 == " " || $0 == "\t" })
            guard afterSpaces.hasPrefix("[ ]") || afterSpaces.hasPrefix("[x]") || afterSpaces.hasPrefix("[X]") else {
                continue
            }
            lines.append(String(rawLine))
        }
        return lines
    }

    private func refreshDebouncedPinnedViewSummariesImmediately() {
        pendingPinnedViewSummariesTask?.cancel()
        pendingPinnedViewSummariesTask = nil
        debouncedPinnedViewSummariesDict = nil
    }

    private func scheduleDebouncedPinnedViewSummariesRefresh() {
        let delayMs = pinnedViewSummariesDebounceMilliseconds
        guard delayMs > 0 else {
            refreshDebouncedPinnedViewSummariesImmediately()
            return
        }
        pendingPinnedViewSummariesTask?.cancel()
        pendingPinnedViewSummariesTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.pendingPinnedViewSummariesTask = nil
            let updated = self.pinnedViewSummariesByPath
            if self.debouncedPinnedViewSummariesDict != updated {
                self.debouncedPinnedViewSummariesDict = updated
                self.debouncedPinnedViewSummariesPaths = self.allPinnedPathsAcrossLayouts
                self.objectWillChange.send()
            }
        }
    }

    /// Sidebar-facing pinned view summaries that avoid synchronous re-evaluation during active
    /// typing (deferring body-only updates until typing settles).
    var sidebarPinnedViewSummariesByPath: [String: ViewSidebarSummary] {
        let currentPinned = allPinnedPathsAcrossLayouts
        if pendingPinnedViewSummariesTask != nil,
           let cached = debouncedPinnedViewSummariesDict,
           debouncedPinnedViewSummariesPaths == currentPinned {
            return cached
        }
        let fresh = pinnedViewSummariesByPath
        debouncedPinnedViewSummariesDict = fresh
        debouncedPinnedViewSummariesPaths = currentPinned
        return fresh
    }

    var pinnedViewSummariesByPath: [String: ViewSidebarSummary] {
        let currentPinned = allPinnedPathsAcrossLayouts
        let fastKey = PinnedViewSummariesFastKey(
            pinnedViewSummariesTick: pinnedViewSummariesTick,
            pinnedPaths: currentPinned,
            currentMemberID: roster?.currentMember?.id,
            rosterSignature: WorkspaceMentions.RosterSignature(roster: roster),
            currentMemberNames: currentMemberMatchNames,
            unseenPaths: unseenPaths,
            todayStart: Calendar.current.startOfDay(for: Date()),
            showHiddenPaths: showHiddenPaths
        )
        if cachedPinnedViewSummariesFastKey == fastKey {
            return cachedPinnedViewSummariesDict
        }
        let pinnedViews: [WorkspaceView] = currentPinned.compactMap { path in
            guard isViewNote(path), let res = resolveView(at: path) else { return nil }
            return res.resolvedView
        }
        let key = ViewSidebarSummariesCacheKey(
            revisionTick: fastKey.pinnedViewSummariesTick,
            pinnedViews: pinnedViews,
            currentMemberID: fastKey.currentMemberID,
            rosterSignature: fastKey.rosterSignature,
            currentMemberNames: fastKey.currentMemberNames,
            unseenPaths: fastKey.unseenPaths,
            todayStart: fastKey.todayStart,
            showHiddenPaths: fastKey.showHiddenPaths
        )
        if cachedViewSidebarSummariesKey == key {
            let dict: [String: ViewSidebarSummary] = Dictionary(uniqueKeysWithValues: cachedViewSidebarSummaries.map { ($0.view.id.lowercased(), $0) })
            cachedPinnedViewSummariesFastKey = fastKey
            cachedPinnedViewSummariesDict = dict
            return dict
        }
        let context = ViewEvaluator.Context(
            index: index,
            textForPath: { self.text(for: $0) },
            currentMemberID: key.currentMemberID,
            roster: roster,
            currentMemberNames: currentMemberMatchNames,
            unseenPaths: key.unseenPaths,
            presenceByPath: presenceByPath,
            propertyRegistry: propertyRegistry,
            includeHidden: showHiddenPaths,
            isScopeHidden: { self.isHidden(scopePath: $0) },
            livePropertiesByPath: liveQueryPropertiesByPath,
            unavailablePropertyKeys: unavailablePropertyKeys
        )
        let summaries = pinnedViews.map { ViewEvaluator.sidebarSummary(for: $0, context: context) }
        let dict: [String: ViewSidebarSummary] = Dictionary(uniqueKeysWithValues: summaries.map { ($0.view.id.lowercased(), $0) })
        cachedViewSidebarSummariesKey = key
        cachedViewSidebarSummaries = summaries
        cachedPinnedViewSummariesFastKey = fastKey
        cachedPinnedViewSummariesDict = dict
        return dict
    }

    func recordRecentSearch(_ entry: RecentSearchEntry) {
        recentSearches = recentSearchesStore.record(entry)
    }

    func deleteRecentSearch(id: String) {
        recentSearches = recentSearchesStore.delete(id: id)
    }

    func clearRecentSearches() {
        recentSearches = recentSearchesStore.clear()
    }
}
