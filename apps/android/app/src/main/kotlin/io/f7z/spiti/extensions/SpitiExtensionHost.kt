package io.f7z.spiti.extensions

import androidx.compose.runtime.Composable
import io.f7z.spiti.extensionpoints.ExtensionHost
import io.f7z.spiti.extensionpoints.MentionEntity
import io.f7z.spiti.extensionpoints.PluginAppSettingsEntry
import io.f7z.spiti.extensionpoints.PluginComputedPropertyDescriptor
import io.f7z.spiti.extensionpoints.PluginEditorDecoration
import io.f7z.spiti.extensionpoints.PluginEditorHost
import io.f7z.spiti.extensionpoints.PluginEditorOverlay
import io.f7z.spiti.extensionpoints.PluginEditorSelection
import io.f7z.spiti.extensionpoints.PluginEditorSelectionAction
import io.f7z.spiti.extensionpoints.PluginGroupMember
import io.f7z.spiti.extensionpoints.PluginLauncherCommand
import io.f7z.spiti.extensionpoints.PluginMetadataSink
import io.f7z.spiti.extensionpoints.PluginMountBinding
import io.f7z.spiti.extensionpoints.PluginMountPoint
import io.f7z.spiti.extensionpoints.PluginNoteDataChange
import io.f7z.spiti.extensionpoints.PluginNoteDataHost
import io.f7z.spiti.extensionpoints.PluginNoteMetadataField
import io.f7z.spiti.extensionpoints.PluginPathOverflowAction
import io.f7z.spiti.extensionpoints.PluginPathSettingsSection
import io.f7z.spiti.extensionpoints.PluginScopedId
import io.f7z.spiti.extensionpoints.PluginStatusTone
import io.f7z.spiti.extensionpoints.PluginTransportException
import io.f7z.spiti.extensionpoints.PluginVirtualNode
import io.f7z.spiti.extensionpoints.PluginVirtualPage
import io.f7z.spiti.extensionpoints.SpitiLocalStore
import io.f7z.spiti.extensionpoints.SpitiModule
import io.f7z.spiti.extensionpoints.SpitiServices
import io.f7z.spiti.extensionpoints.runPluginHookSafely
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiPluginException
import uniffi.notes_peer.FfiPluginNoteProperty
import uniffi.notes_peer.FfiResolvedPath
import uniffi.notes_peer.FfiStatusTone
import uniffi.notes_peer.FfiVirtualNode
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.canonicalPluginMountPath
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

data class PluginHostState(
    val compiledPluginIds: Set<String> = emptySet(),
    val compiledDisplayNames: Map<String, String> = emptyMap(),
    val mountPoints: List<PluginMountPoint> = emptyList(),
    val mounts: List<PluginMountBinding> = emptyList(),
    val virtualChildrenByPath: Map<String, List<PluginVirtualNode>> = emptyMap(),
    val activeOverlay: PluginEditorOverlay? = null,
    val focusedDecoration: Pair<PluginScopedId, String>? = null,
    val sheetNonce: Long = 0L,
    val presentedSheet: (@Composable () -> Unit)? = null,
)

data class HostPluginLauncherCommand(
    val pluginId: String,
    val canonicalCommandId: String,
    val command: PluginLauncherCommand,
)

data class RegistrationDriftReport(
    val missingInRust: Set<String>,
    val missingInKotlin: Set<String>,
) {
    val isHealthy: Boolean get() = missingInRust.isEmpty() && missingInKotlin.isEmpty()
}

object PluginRegistrationAudit {
    fun verify(
        expectedProductionIds: Set<String>,
        compiledKotlinIds: Set<String>,
        compiledRustIds: Set<String>,
    ): RegistrationDriftReport = RegistrationDriftReport(
        missingInRust = expectedProductionIds - compiledRustIds,
        missingInKotlin = expectedProductionIds - compiledKotlinIds,
    )
}

interface PluginHostStoreAdapter {
    val activePeer: LocalNotes?
    val activeGroupId: String?
    val selectedLogicalPath: String?
    val currentUserName: String
    val groupMembers: List<PluginGroupMember>
    fun pathExists(logicalPath: String): Boolean
    fun noteProperties(logicalPath: String): Map<String, String>
    fun noteBindings(propertyKey: String): List<Pair<String, String>>
    fun openPath(logicalPath: String)
    fun upsertVirtualMember(stableKey: String, name: String, detail: String?): PluginGroupMember
    fun removeGroupMember(id: String)
    fun replacePluginMetadata(
        groupId: String?,
        peer: LocalNotes?,
        pluginId: String,
        byLogicalPath: Map<String, List<PluginNoteMetadataField>>,
    )
    fun applyPersistedPluginPropertyDelta(
        peer: LocalNotes,
        logicalPath: String,
        updatedProperties: List<FfiPluginNoteProperty>,
    )
    fun onPluginStateChanged()
}

/**
 * Thin Android runtime host owning a workspace-scoped `ExtensionHost` and bridging
 * `WorkspaceStore` + `LocalNotes` mount/snapshot state.
 */
class SpitiExtensionHost(
    modules: List<SpitiModule>? = null,
    override val localStore: SpitiLocalStore = SpitiLocalStore(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : SpitiServices {

    private val _state = MutableStateFlow(PluginHostState())
    val state: StateFlow<PluginHostState> = _state.asStateFlow()

    private val _noteDataChanges = MutableSharedFlow<PluginNoteDataChange>(extraBufferCapacity = 64)
    val noteDataChanges: SharedFlow<PluginNoteDataChange> = _noteDataChanges.asSharedFlow()

    private val _noteContentChanges = MutableSharedFlow<String?>(extraBufferCapacity = 64)
    val noteContentChanges: SharedFlow<String?> = _noteContentChanges.asSharedFlow()

    private val _editorDecorationsInvalidated = MutableSharedFlow<String?>(extraBufferCapacity = 64)
    val editorDecorationsInvalidated: SharedFlow<String?> = _editorDecorationsInvalidated.asSharedFlow()

    private val _blockHostInvalidated = MutableSharedFlow<Int>(extraBufferCapacity = 16)
    val blockHostInvalidated: SharedFlow<Int> = _blockHostInvalidated.asSharedFlow()

    private val nextRevision = AtomicInteger(0)
    private val noteDataRevisionsByPath = ConcurrentHashMap<String, Int>()
    @Volatile private var wildcardNoteDataRevision: Int = 0
    private val noteContentRevisionsByPath = ConcurrentHashMap<String, Int>()
    @Volatile private var wildcardNoteContentRevision: Int = 0
    private val editorDecorationRevisionsByPath = ConcurrentHashMap<String, Int>()
    @Volatile private var wildcardEditorDecorationRevision: Int = 0
    private val _blockHostRevision = AtomicInteger(0)
    val blockHostRevision: Int get() = _blockHostRevision.get()

    private var adapter: PluginHostStoreAdapter? = null
    private var lastPeerIdentity: Int? = null
    @Volatile private var cachedPeer: LocalNotes? = null
    @Volatile private var cachedMosaicoBridge: MosaicoClientBridge? = null
    @Volatile private var cachedPadBridge: PadStoreBridge? = null
    private val activeComputedMetadataPeerByPlugin = mutableMapOf<String, Int>()

    var editorSelectionProvider: (() -> PluginEditorSelection?)? = null
    var scrollToSourceRangeHandler: ((String, Int, Int, Boolean) -> Unit)? = null

    val extensionHost: ExtensionHost = ExtensionHost(services = this)

    init {
        val resolvedModules = modules ?: SpitiModules.defaultModules(
            mosaicoClientProvider = ::resolveMosaicoBridge,
            padStoreProvider = ::resolvePadBridge,
            scope = scope,
        )
        SpitiModules.registerAll(extensionHost, resolvedModules)
    }

    private fun resolveMosaicoBridge(): MosaicoClientBridge? {
        val peer = adapter?.activePeer ?: return null
        if (peer !== cachedPeer) {
            rebindPeerBridges(peer)
        }
        return cachedMosaicoBridge
    }

    private fun resolvePadBridge(): PadStoreBridge? {
        val peer = adapter?.activePeer ?: return null
        if (peer !== cachedPeer) {
            rebindPeerBridges(peer)
        }
        return cachedPadBridge
    }

    private fun rebindPeerBridges(peer: LocalNotes?) {
        if (peer == null) {
            cachedPeer = null
            cachedMosaicoBridge = null
            cachedPadBridge = null
            return
        }
        if (peer === cachedPeer && cachedMosaicoBridge != null && cachedPadBridge != null) {
            return
        }
        cachedPeer = peer
        cachedMosaicoBridge = MosaicoClientBridge(peer.mosaicoClient())
        cachedPadBridge = PadStoreBridge(peer.padStore(), ::documentRevision)
    }

    private fun allocateRevision(): Int = nextRevision.incrementAndGet()

    fun noteDataRevision(logicalPath: String): Int {
        val key = canonicalLogicalPath(logicalPath)
        return maxOf(noteDataRevisionsByPath[key] ?: 0, wildcardNoteDataRevision)
    }

    fun noteContentRevision(logicalPath: String): Int {
        val key = canonicalLogicalPath(logicalPath)
        return maxOf(noteContentRevisionsByPath[key] ?: 0, wildcardNoteContentRevision)
    }

    fun documentRevision(logicalPath: String): Int =
        maxOf(noteContentRevision(logicalPath), noteDataRevision(logicalPath))

    fun editorDecorationRevision(logicalPath: String): Int {
        val key = canonicalLogicalPath(logicalPath)
        return maxOf(editorDecorationRevisionsByPath[key] ?: 0, wildcardEditorDecorationRevision)
    }

    private val noteDataBridge = object : PluginNoteDataHost {
        override fun dataRevision(logicalPath: String): Int = this@SpitiExtensionHost.noteDataRevision(logicalPath)
        override fun documentRevision(logicalPath: String): Int = this@SpitiExtensionHost.documentRevision(logicalPath)

        override fun changes(logicalPath: String, pluginId: String?): Flow<PluginNoteDataChange> {
            val target = canonicalLogicalPath(logicalPath)
            val normalizedPlugin = pluginId?.trim()?.takeIf { it.isNotEmpty() }
            return noteDataChanges.filter { change ->
                val pathMatches = change.logicalPath == null || change.logicalPath == target
                val pluginMatches = normalizedPlugin == null || change.pluginId == null || change.pluginId == normalizedPlugin
                pathMatches && pluginMatches
            }
        }

        override fun documentChanges(logicalPath: String): Flow<Int> {
            val target = canonicalLogicalPath(logicalPath)
            val dataEvents = noteDataChanges.filter { it.logicalPath == null || it.logicalPath == target }.map { Unit }
            val contentEvents = noteContentChanges.filter { it == null || it == target }.map { Unit }
            return merge(dataEvents, contentEvents).map { documentRevision(target) }
        }

        override fun notifyLocalMutation(logicalPath: String, pluginId: String) {
            notifyScopedNoteDataMutation(logicalPath, pluginId)
        }
    }

    private val editorBridge = object : PluginEditorHost {
        override val currentSelection: PluginEditorSelection?
            get() = editorSelectionProvider?.invoke()
        override val currentUserName: String
            get() = adapter?.currentUserName ?: "User"
        override fun scrollToSourceRange(
            logicalPath: String,
            utf16Start: Int,
            utf16EndExclusive: Int,
            pulseHighlight: Boolean,
        ) {
            scrollToSourceRangeHandler?.invoke(logicalPath, utf16Start, utf16EndExclusive, pulseHighlight)
        }
        override fun invalidateDecorations(logicalPath: String) {
            this@SpitiExtensionHost.invalidateEditorDecorations(logicalPath)
        }
        override fun presentEditorOverlay(overlay: PluginEditorOverlay) {
            _state.update { it.copy(activeOverlay = overlay) }
        }
        override fun focusEditorDecoration(key: PluginScopedId, logicalPath: String) {
            _state.update { it.copy(focusedDecoration = key to canonicalLogicalPath(logicalPath)) }
        }
    }

    override val noteData: PluginNoteDataHost get() = noteDataBridge
    override val editor: PluginEditorHost get() = editorBridge
    override val activeGroupId: String? get() = adapter?.activeGroupId
    override val selectedLogicalPath: String? get() = adapter?.selectedLogicalPath
    override val groupMembers: List<PluginGroupMember> get() = adapter?.groupMembers.orEmpty()

    fun attach(adapter: PluginHostStoreAdapter) {
        this.adapter = adapter
        refreshFromPeer()
    }

    fun refreshFromPeer() {
        val peer = adapter?.activePeer
        if (peer == null) {
            val hadPeer = lastPeerIdentity != null
            lastPeerIdentity = null
            rebindPeerBridges(null)
            reconcileComputedMetadataLifecycles(peer = null)
            if (hadPeer) {
                extensionHost.notifyWorkspaceAttached()
            }
            _state.update {
                it.copy(
                    compiledPluginIds = emptySet(),
                    compiledDisplayNames = emptyMap(),
                    mountPoints = emptyList(),
                    mounts = emptyList(),
                    virtualChildrenByPath = emptyMap(),
                )
            }
            return
        }

        rebindPeerBridges(peer)
        val descriptors = runCatching { peer.compiledPlugins() }.getOrDefault(emptyList())
        val compiledIds = descriptors.map { it.id }.toSet()
        val displayNames = descriptors.associate { it.id to it.displayName }
        val mounts = runCatching { peer.pluginMounts() }.getOrDefault(emptyList()).map(::mapBinding)
        val mountPoints = runCatching { peer.workspaceMountPoints() }.getOrDefault(emptyList()).map {
            PluginMountPoint(
                mountId = it.mountId,
                logicalPath = it.logicalPath,
                parentLogicalPath = it.parentLogicalPath,
                title = it.title,
                pluginId = it.pluginId,
                available = it.available,
            )
        }

        _state.update {
            it.copy(
                compiledPluginIds = compiledIds,
                compiledDisplayNames = displayNames,
                mounts = mounts,
                mountPoints = mountPoints,
            )
        }

        val identity = System.identityHashCode(peer)
        if (lastPeerIdentity != identity) {
            lastPeerIdentity = identity
            extensionHost.notifyWorkspaceAttached()
        }
        reconcileComputedMetadataLifecycles(peer)
    }

    fun shutdown() {
        lastPeerIdentity = null
        rebindPeerBridges(null)
        reconcileComputedMetadataLifecycles(peer = null)
        extensionHost.shutdown()
    }

    fun displayName(pluginId: String): String =
        _state.value.compiledDisplayNames[pluginId]
            ?: extensionHost.registeredModules.firstOrNull { it.id == pluginId }?.displayName
            ?: pluginId.replaceFirstChar { it.uppercase(Locale.US) }

    // --- Virtual Mounts & Path Resolution ---

    suspend fun resolvePath(logicalPath: String): FfiResolvedPath? {
        val peer = adapter?.activePeer ?: return null
        return withContext(Dispatchers.IO) {
            runCatching { peer.resolvePath(logicalPath) }.getOrNull()
        }
    }

    fun loadVirtualChildrenIfNeeded(logicalPath: String) {
        scope.launch {
            val page = runCatching { listVirtualChildren(logicalPath, cursor = null, limit = 100) }.getOrNull()
                ?: return@launch
            _state.update { current ->
                current.copy(virtualChildrenByPath = current.virtualChildrenByPath + (logicalPath to page.nodes))
            }
        }
    }

    fun makeResourceView(resourceKind: String, logicalPath: String): (@Composable () -> Unit)? =
        extensionHost.virtualMounts.makeResourceView(resourceKind, logicalPath)

    fun makeMountEditorView(
        pluginId: String,
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSaved: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit)? =
        extensionHost.virtualMounts.makeMountEditorView(pluginId, binding, suggestedMountPath, onSaved, onCancel)

    // --- Editor, Chrome & Commands ---

    val registeredFenceLanguages: Set<String>
        get() = extensionHost.editor.registeredFenceLanguages

    fun makeFencedBlockView(language: String, source: String, noteLogicalPath: String): (@Composable () -> Unit)? =
        extensionHost.editor.makeFencedBlockView(language, source, noteLogicalPath)

    fun mentionEntities(query: String): List<MentionEntity> =
        extensionHost.editor.mentionEntities(query)

    fun appSettingsEntries(): List<PluginAppSettingsEntry> =
        extensionHost.chrome.appSettingsEntries()

    fun pathOverflowActions(resourceKind: String, logicalPath: String): List<PluginPathOverflowAction> =
        extensionHost.chrome.pathOverflowActions(resourceKind, logicalPath)

    fun pathSettingsSections(resourceKind: String, logicalPath: String): List<PluginPathSettingsSection> =
        extensionHost.chrome.pathSettingsSections(resourceKind, logicalPath)

    fun launcherCommands(): List<HostPluginLauncherCommand> = buildList {
        val seen = mutableSetOf<String>()
        for (provider in extensionHost.commands.allProviders()) {
            val items = runPluginHookSafely(emptyList()) { provider.commands() }
            for (item in items) {
                val canonical = canonicalPluginCommandId(provider.moduleId, item.id) ?: continue
                if (!seen.add(canonical)) continue
                val prefixedTitle = if (item.title.startsWith("${provider.displayName}: ")) {
                    item.title
                } else {
                    "${provider.displayName}: ${item.title}"
                }
                add(
                    HostPluginLauncherCommand(
                        pluginId = provider.moduleId,
                        canonicalCommandId = canonical,
                        command = item.copy(title = prefixedTitle),
                    ),
                )
            }
        }
    }

    fun editorDecorations(logicalPath: String): List<PluginEditorDecoration> =
        extensionHost.editor.allExtensions().flatMap { ext ->
            runPluginHookSafely(emptyList()) { ext.decorations(logicalPath) }
        }

    fun onEditorDecorationTapped(pluginId: String, decorationId: String, logicalPath: String) {
        val ext = extensionHost.editor.extension(pluginId) ?: return
        runPluginHookSafely(Unit) { ext.onDecorationTapped(decorationId, logicalPath) }
    }

    fun editorAnnotationCard(
        pluginId: String,
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? {
        val ext = extensionHost.editor.extension(pluginId) ?: return null
        return runPluginHookSafely(null) { ext.annotationCard(decorationId, logicalPath, isFocused, onDismiss) }
    }

    fun editorOverlayView(
        overlay: PluginEditorOverlay,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? {
        val ext = extensionHost.editor.extension(overlay.pluginId) ?: return null
        return runPluginHookSafely(null) { ext.overlayView(overlay, onDismiss) }
    }

    fun editorSelectionActions(selection: PluginEditorSelection): List<PluginEditorSelectionAction> =
        extensionHost.editor.allExtensions().flatMap { ext ->
            runPluginHookSafely(emptyList()) { ext.selectionActions(selection) }
        }

    fun clearEditorOverlay() {
        _state.update { it.copy(activeOverlay = null) }
    }

    fun clearFocusedDecoration() {
        _state.update { it.copy(focusedDecoration = null) }
    }

    // --- Computed Metadata ---

    val computedPropertyDescriptors: List<PluginComputedPropertyDescriptor>
        get() = extensionHost.chrome.allComputedPropertyProviders().flatMap { it.descriptors }

    fun computedPropertyDescriptors(pluginId: String): List<PluginComputedPropertyDescriptor> =
        extensionHost.chrome.allComputedPropertyProviders()
            .filter { it.moduleId == pluginId }
            .flatMap { it.descriptors }

    private fun reconcileComputedMetadataLifecycles(peer: LocalNotes?) {
        val groupId = adapter?.activeGroupId
        val nextPeerId = peer?.let(System::identityHashCode)
        for (provider in extensionHost.chrome.allComputedPropertyProviders()) {
            val boundPeerId = activeComputedMetadataPeerByPlugin[provider.moduleId]
            if (boundPeerId == nextPeerId) continue
            if (boundPeerId != null) {
                activeComputedMetadataPeerByPlugin.remove(provider.moduleId)
                val teardownSink = PluginMetadataSink { byLogicalPath ->
                    adapter?.replacePluginMetadata(groupId, null, provider.moduleId, byLogicalPath)
                }
                runPluginHookSafely(Unit) { provider.onLifecycleChanged(false, teardownSink) }
            }
            if (peer != null && nextPeerId != null) {
                activeComputedMetadataPeerByPlugin[provider.moduleId] = nextPeerId
                val activeSink = PluginMetadataSink { byLogicalPath ->
                    adapter?.replacePluginMetadata(groupId, peer, provider.moduleId, byLogicalPath)
                }
                runPluginHookSafely(Unit) { provider.onLifecycleChanged(true, activeSink) }
            }
        }
    }

    // --- Change Invalidation ---

    fun emitWildcardNoteDataChange() {
        val rev = allocateRevision()
        wildcardNoteDataRevision = rev
        _noteDataChanges.tryEmit(PluginNoteDataChange(logicalPath = null, pluginId = null, revision = rev))
        invalidateEditorDecorations(null)
    }

    fun notifyScopedNoteDataMutation(logicalPath: String, pluginId: String?) {
        val key = canonicalLogicalPath(logicalPath)
        val rev = allocateRevision()
        noteDataRevisionsByPath[key] = rev
        _noteDataChanges.tryEmit(PluginNoteDataChange(logicalPath = key, pluginId = pluginId, revision = rev))
        invalidateEditorDecorations(key)
    }

    fun recordWildcardNoteContentChange() {
        wildcardNoteContentRevision = allocateRevision()
        _noteContentChanges.tryEmit(null)
    }

    fun recordNoteContentChanges(logicalPaths: Collection<String>) {
        if (logicalPaths.isEmpty()) return
        for (path in logicalPaths) {
            val key = canonicalLogicalPath(path)
            noteContentRevisionsByPath[key] = allocateRevision()
            _noteContentChanges.tryEmit(key)
        }
    }

    fun invalidateEditorDecorations(logicalPath: String?) {
        val rev = allocateRevision()
        if (logicalPath == null) {
            wildcardEditorDecorationRevision = rev
            _editorDecorationsInvalidated.tryEmit(null)
        } else {
            val key = canonicalLogicalPath(logicalPath)
            editorDecorationRevisionsByPath[key] = rev
            _editorDecorationsInvalidated.tryEmit(key)
        }
    }

    fun invalidateBlockHost() {
        val rev = _blockHostRevision.incrementAndGet()
        _blockHostInvalidated.tryEmit(rev)
    }

    // --- SpitiServices Implementation ---

    override fun pathExists(logicalPath: String): Boolean = adapter?.pathExists(logicalPath) == true
    override fun mountPoints(pluginId: String): List<PluginMountPoint> = _state.value.mountPoints.filter { it.pluginId == pluginId }
    override fun mountBindings(pluginId: String): List<PluginMountBinding> = _state.value.mounts.filter { it.pluginId == pluginId }

    override fun canonicalMountPath(path: String, relativeTo: String?): String = try {
        canonicalPluginMountPath(path, relativeTo)
    } catch (error: Throwable) {
        throw mapPluginTransportError(error)
    }

    override fun removeMount(id: String) {
        val peer = adapter?.activePeer ?: return
        runCatching { peer.removePluginMount(id) }
        refreshFromPeer()
        adapter?.onPluginStateChanged()
    }

    override fun refreshMounts() {
        refreshFromPeer()
        adapter?.onPluginStateChanged()
    }

    override fun upsertGroupMember(stableKey: String, name: String, detail: String?): PluginGroupMember =
        adapter?.upsertVirtualMember(stableKey, name, detail) ?: PluginGroupMember(stableKey, name, detail)

    override fun removeGroupMember(id: String) {
        adapter?.removeGroupMember(id)
    }

    override fun presentSheet(content: @Composable () -> Unit) {
        _state.update { it.copy(sheetNonce = it.sheetNonce + 1, presentedSheet = content) }
    }

    override fun dismissSheet() {
        _state.update { it.copy(presentedSheet = null) }
    }

    override fun noteProperties(logicalPath: String): Map<String, String> =
        adapter?.noteProperties(logicalPath).orEmpty()

    override fun noteBindings(propertyKey: String): List<Pair<String, String>> =
        adapter?.noteBindings(propertyKey).orEmpty()

    override suspend fun listVirtualChildren(
        logicalPath: String,
        cursor: String?,
        limit: Int,
    ): PluginVirtualPage {
        val peer = adapter?.activePeer ?: return PluginVirtualPage(emptyList(), null)
        return withContext(Dispatchers.IO) {
            try {
                val page = peer.listVirtualChildren(logicalPath, cursor, limit.toUInt())
                PluginVirtualPage(nodes = page.nodes.map(::mapNode), nextCursor = page.nextCursor)
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
    }

    override fun openPath(logicalPath: String) {
        adapter?.openPath(logicalPath)
    }

    companion object {
        private val validSegment = Regex("^[a-z0-9_-]+$")

        fun canonicalPluginCommandId(pluginId: String, actionId: String): String? {
            val p = pluginId.trim()
            val a = actionId.trim()
            if (p.isEmpty() || a.isEmpty() || a.contains('.')) return null
            if (!validSegment.matches(p) || !validSegment.matches(a)) return null
            return "plugin.$p.$a"
        }

        fun canonicalLogicalPath(path: String): String {
            val trimmed = path.trim()
            if (trimmed.isEmpty() || trimmed == "/") return "/"
            val normalized = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
            return normalized.trimEnd('/').lowercase(Locale.ROOT)
        }

        private fun mapPluginTransportError(error: Throwable): Throwable = when (error) {
            is PluginTransportException -> error
            is FfiPluginException.NotFound -> PluginTransportException.Unavailable(error.detail, error)
            is FfiPluginException.Conflict -> PluginTransportException.ProviderFailure(error.detail, error)
            is FfiPluginException.CapabilityDenied -> PluginTransportException.ProviderFailure(error.detail, error)
            is FfiPluginException.InvalidConfig -> PluginTransportException.ProviderFailure(error.detail, error)
            is FfiPluginException.InvalidAction -> PluginTransportException.ProviderFailure(error.detail, error)
            is FfiPluginException.ProviderFailure -> PluginTransportException.ProviderFailure(error.detail, error)
            else -> error
        }

        private fun mapBinding(b: FfiMountBinding): PluginMountBinding = PluginMountBinding(
            id = b.id,
            pluginId = b.pluginId,
            mountPath = b.mountPath,
            pattern = b.pattern,
            optionsJson = b.optionsJson,
            sourceToken = b.sourceToken,
        )

        private fun mapNode(n: FfiVirtualNode): PluginVirtualNode = PluginVirtualNode(
            logicalPath = n.logicalPath,
            relPath = n.relPath,
            title = n.title,
            resourceKind = n.resourceKind,
            isContainer = n.isContainer,
            icon = n.icon,
            badgeText = n.badgeText,
            statusTone = n.statusTone?.let(::mapTone),
        )

        private fun mapTone(t: FfiStatusTone): PluginStatusTone = when (t) {
            FfiStatusTone.NEUTRAL -> PluginStatusTone.NEUTRAL
            FfiStatusTone.ACTIVE -> PluginStatusTone.ACTIVE
            FfiStatusTone.WARNING -> PluginStatusTone.WARNING
            FfiStatusTone.ERROR -> PluginStatusTone.ERROR
        }
    }
}
