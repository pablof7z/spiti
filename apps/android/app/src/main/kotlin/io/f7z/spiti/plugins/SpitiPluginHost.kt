package io.f7z.spiti.plugins

import androidx.compose.runtime.Composable
import io.f7z.spiti.peer.notesPeerRevisionFlow
import io.f7z.spiti.pluginkit.MentionEntity
import io.f7z.spiti.pluginkit.PluginActionResult
import io.f7z.spiti.pluginkit.PluginAppSettingsEntry
import io.f7z.spiti.pluginkit.PluginArtifactPayload
import io.f7z.spiti.pluginkit.PluginComputedPropertyDescriptor
import io.f7z.spiti.pluginkit.PluginComputedPropertyProviding
import io.f7z.spiti.pluginkit.PluginEditorDecoration
import io.f7z.spiti.pluginkit.PluginEditorDecorationProviding
import io.f7z.spiti.pluginkit.PluginEditorHost
import io.f7z.spiti.pluginkit.PluginEditorOverlay
import io.f7z.spiti.pluginkit.PluginEditorOverlayProviding
import io.f7z.spiti.pluginkit.PluginEditorSelection
import io.f7z.spiti.pluginkit.PluginEditorSelectionAction
import io.f7z.spiti.pluginkit.PluginEditorSelectionActionProviding
import io.f7z.spiti.pluginkit.PluginFencedBlockProviding
import io.f7z.spiti.pluginkit.PluginGroupMember
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginInspectorTab
import io.f7z.spiti.pluginkit.PluginInspectorTabProviding
import io.f7z.spiti.pluginkit.PluginLauncherCommand
import io.f7z.spiti.pluginkit.PluginLauncherCommandProviding
import io.f7z.spiti.pluginkit.PluginMentionProviding
import io.f7z.spiti.pluginkit.PluginMetadataSink
import io.f7z.spiti.pluginkit.PluginMountBinding
import io.f7z.spiti.pluginkit.PluginMountEditorProviding
import io.f7z.spiti.pluginkit.PluginMountPoint
import io.f7z.spiti.pluginkit.PluginNoteActionResult
import io.f7z.spiti.pluginkit.PluginNoteDataChange
import io.f7z.spiti.pluginkit.PluginNoteDataHost
import io.f7z.spiti.pluginkit.PluginNoteMetadataField
import io.f7z.spiti.pluginkit.PluginPathOverflowAction
import io.f7z.spiti.pluginkit.PluginPathOverflowActionProviding
import io.f7z.spiti.pluginkit.PluginPathSettingsSection
import io.f7z.spiti.pluginkit.PluginPathSettingsSectionProviding
import io.f7z.spiti.pluginkit.PluginProviderDelta
import io.f7z.spiti.pluginkit.PluginResourceProviding
import io.f7z.spiti.pluginkit.PluginScopedId
import io.f7z.spiti.pluginkit.PluginStatusTone
import io.f7z.spiti.pluginkit.PluginTransportException
import io.f7z.spiti.pluginkit.PluginVirtualNode
import io.f7z.spiti.pluginkit.PluginVirtualPage
import io.f7z.spiti.pluginkit.SpitiLocalStore
import io.f7z.spiti.pluginkit.SpitiUIPlugin
import io.f7z.spiti.pluginkit.runPluginHookSafely
import kotlinx.coroutines.CancellationException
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
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiArtifactPayload
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiPluginDescriptor
import uniffi.notes_peer.FfiPluginError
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
 * Central runtime plugin host for Spiti+ Android (one instance owned by `WorkspaceStore`).
 * Mirrors `SpitiPluginHost.swift` with the 12 opt-in capability protocols (`e4a8be12`)
 * and boundary-isolation guards (`cf94740e`).
 */
class SpitiPluginHost(
    val uiPlugins: List<SpitiUIPlugin> = GeneratedPluginRegistry.compiledUIPlugins(),
    override val localStore: SpitiLocalStore = SpitiLocalStore(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : PluginHostContext {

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
    private val activeComputedMetadataPluginIds = mutableSetOf<String>()

    var editorSelectionProvider: (() -> PluginEditorSelection?)? = null
    var scrollToSourceRangeHandler: ((String, Int, Int, Boolean) -> Unit)? = null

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
        override fun dataRevision(logicalPath: String): Int = this@SpitiPluginHost.noteDataRevision(logicalPath)
        override fun documentRevision(logicalPath: String): Int = this@SpitiPluginHost.documentRevision(logicalPath)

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
            val dataEvents = noteDataChanges
                .filter { it.logicalPath == null || it.logicalPath == target }
                .map { Unit }
            val contentEvents = noteContentChanges
                .filter { it == null || it == target }
                .map { Unit }
            return merge(dataEvents, contentEvents).map { documentRevision(target) }
        }

        override suspend fun invokeNoteAction(
            logicalPath: String,
            pluginId: String,
            actionId: String,
            payloadJson: String,
            author: String,
            role: String,
        ): PluginNoteActionResult {
            val peer = adapter?.activePeer
                ?: return PluginNoteActionResult(ok = false, payloadJson = "{}")
            val result = withContext(Dispatchers.IO) {
                try {
                    peer.invokePluginNoteAction(logicalPath, pluginId, actionId, payloadJson, author, role, null)
                } catch (error: Throwable) {
                    throw mapPluginTransportError(error)
                }
            }
            if (result.didMutate && adapter?.activePeer === peer) {
                adapter?.applyPersistedPluginPropertyDelta(peer, logicalPath, result.updatedProperties)
                notifyScopedNoteDataMutation(logicalPath, pluginId)
            }
            return PluginNoteActionResult(ok = true, payloadJson = result.payloadJson)
        }
    }

    private val editorBridge = object : PluginEditorHost {
        override val currentSelection: PluginEditorSelection?
            get() = editorSelectionProvider?.invoke()

        override val currentUserName: String
            get() = adapter?.currentUserName?.takeIf { it.isNotBlank() } ?: "User"

        override fun scrollToSourceRange(
            logicalPath: String,
            utf16Start: Int,
            utf16EndExclusive: Int,
            pulseHighlight: Boolean,
        ) {
            scrollToSourceRangeHandler?.invoke(logicalPath, utf16Start, utf16EndExclusive, pulseHighlight)
        }

        override fun invalidateDecorations(logicalPath: String) {
            invalidateEditorDecorations(logicalPath)
        }

        override fun presentEditorOverlay(overlay: PluginEditorOverlay) {
            _state.update { it.copy(activeOverlay = overlay) }
        }

        override fun focusEditorDecoration(key: PluginScopedId, logicalPath: String) {
            _state.update { it.copy(focusedDecoration = key to logicalPath) }
        }
    }

    override val noteData: PluginNoteDataHost get() = noteDataBridge
    override val editor: PluginEditorHost get() = editorBridge

    init {
        scope.launch {
            var first = true
            localStore.revision.collect {
                if (first) {
                    first = false
                    return@collect
                }
                if (adapter?.activePeer != null) {
                    bumpBlockHostRevision()
                    for (plugin in uiPlugins) {
                        runPluginHookSafely(Unit) { plugin.onHostAttached(this@SpitiPluginHost) }
                    }
                    syncComputedMetadataLifecycle(forceNotifyActive = true)
                }
            }
        }
    }

    fun attach(adapter: PluginHostStoreAdapter) {
        this.adapter = adapter
        for (plugin in uiPlugins) {
            runPluginHookSafely(Unit) { plugin.onHostAttached(this) }
        }
        refreshFromPeer()
    }

    fun refreshFromPeer() {
        val peer = adapter?.activePeer
        if (peer == null) {
            lastPeerIdentity = null
            _state.update {
                it.copy(
                    compiledPluginIds = emptySet(),
                    compiledDisplayNames = emptyMap(),
                    mountPoints = emptyList(),
                    mounts = emptyList(),
                    virtualChildrenByPath = emptyMap(),
                )
            }
            emitWildcardNoteDataChange()
            syncComputedMetadataLifecycle(forceNotifyActive = false)
            return
        }

        val peerIdentity = System.identityHashCode(peer)
        val peerChanged = lastPeerIdentity != peerIdentity
        if (peerChanged) {
            lastPeerIdentity = peerIdentity
            for (plugin in uiPlugins) {
                runPluginHookSafely(Unit) { plugin.onHostAttached(this) }
            }
        }

        val descriptors: List<FfiPluginDescriptor> = runCatching { peer.compiledPlugins() }.getOrDefault(emptyList())
        val mountBindings = runCatching { peer.pluginMounts() }.getOrNull()?.map(::mapBinding).orEmpty()
        val mountPointNodes = runCatching { peer.workspaceMountPoints() }.getOrDefault(emptyList()).map {
            PluginMountPoint(
                mountId = it.mountId,
                logicalPath = it.logicalPath,
                parentLogicalPath = it.parentLogicalPath,
                title = it.title,
                pluginId = it.pluginId,
                available = it.available,
            )
        }

        _state.update { prev ->
            val availableMountPrefixes = mountPointNodes
                .filter { it.available }
                .map { it.logicalPath.lowercase() }
            val filteredChildren = prev.virtualChildrenByPath.filterKeys { path ->
                val lower = path.lowercase()
                availableMountPrefixes.any { prefix -> lower == prefix || lower.startsWith("$prefix/") }
            }
            prev.copy(
                compiledPluginIds = descriptors.map { it.id }.toSet(),
                compiledDisplayNames = descriptors.associate { it.id to it.displayName },
                mountPoints = mountPointNodes,
                mounts = mountBindings,
                virtualChildrenByPath = filteredChildren,
            )
        }
        if (peerChanged) {
            emitWildcardNoteDataChange()
        }
        adapter?.onPluginStateChanged()
        syncComputedMetadataLifecycle(forceNotifyActive = peerChanged)
    }

    fun auditRegistration(
        expectedProductionIds: Set<String> = GeneratedPluginRegistry.expectedProductionPluginIds,
    ): RegistrationDriftReport = PluginRegistrationAudit.verify(
        expectedProductionIds = expectedProductionIds,
        compiledKotlinIds = uiPlugins.map { it.pluginId }.toSet(),
        compiledRustIds = _state.value.compiledPluginIds,
    )

    fun displayName(pluginId: String): String =
        uiPlugins.firstOrNull { it.pluginId == pluginId }?.displayName
            ?: _state.value.compiledDisplayNames[pluginId]
            ?: pluginId.replaceFirstChar { it.uppercase() }

    fun appSettingsEntries(): List<PluginAppSettingsEntry> =
        uiPlugins.mapNotNull { plugin ->
            runPluginHookSafely(null) { plugin.appSettingsEntry(this) }
        }

    fun isKnownVirtualOrUnavailablePath(logicalPath: String): Boolean {
        val mounts = _state.value.mountPoints
        if (mounts.isEmpty()) return false
        val normalized = if (logicalPath.startsWith("/")) logicalPath.lowercase() else "/${logicalPath.lowercase()}"
        return mounts.any { mount ->
            val mountLower = mount.logicalPath.lowercase()
            normalized == mountLower || normalized.startsWith("$mountLower/")
        }
    }

    suspend fun resolvePath(logicalPath: String): FfiResolvedPath? {
        val peer = adapter?.activePeer ?: return null
        return withContext(Dispatchers.IO) {
            runCatching { peer.resolvePath(logicalPath) }.getOrNull()
        }
    }

    fun loadVirtualChildrenIfNeeded(logicalPath: String) {
        if (_state.value.virtualChildrenByPath.containsKey(logicalPath)) return
        scope.launch {
            val page = runCatching { listVirtualChildren(logicalPath, cursor = null, limit = 100) }.getOrNull()
                ?: return@launch
            _state.update { prev ->
                prev.copy(virtualChildrenByPath = prev.virtualChildrenByPath + (logicalPath to page.nodes))
            }
            adapter?.onPluginStateChanged()
        }
    }

    fun clearEditorOverlay() {
        _state.update { it.copy(activeOverlay = null) }
    }

    fun clearFocusedDecoration() {
        _state.update { it.copy(focusedDecoration = null) }
    }

    // --- 12 Capability Queries (Boundary-Isolated) ---

    fun makeResourceView(resourceKind: String, logicalPath: String): (@Composable () -> Unit)? {
        for (plugin in uiPlugins.filterIsInstance<PluginResourceProviding>()) {
            val view = runPluginHookSafely(null) {
                plugin.makeResourceView(resourceKind, logicalPath, this)
            }
            if (view != null) return view
        }
        return null
    }

    fun makeMountEditorView(
        pluginId: String,
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSaved: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit)? {
        val plugin = uiPlugins
            .filterIsInstance<PluginMountEditorProviding>()
            .firstOrNull { it.pluginId == pluginId }
            ?: return null
        return runPluginHookSafely(null) {
            plugin.makeMountEditorView(binding, suggestedMountPath, this, onSaved, onCancel)
        }
    }

    val registeredFenceLanguages: Set<String>
        get() = uiPlugins
            .filterIsInstance<PluginFencedBlockProviding>()
            .flatMap { plugin ->
                runPluginHookSafely(emptySet()) { plugin.registeredFenceLanguages }
            }
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }
            .toSet()

    fun makeFencedBlockView(language: String, source: String, noteLogicalPath: String): (@Composable () -> Unit)? {
        val lower = language.trim().lowercase()
        for (plugin in uiPlugins.filterIsInstance<PluginFencedBlockProviding>()) {
            val langs = runPluginHookSafely(emptySet()) {
                plugin.registeredFenceLanguages.map { it.trim().lowercase() }.toSet()
            }
            if (lower !in langs) continue
            val view = runPluginHookSafely(null) {
                plugin.makeFencedBlockView(lower, source, noteLogicalPath, this)
            }
            if (view != null) return view
        }
        return null
    }

    fun inspectorTabs(logicalPath: String): List<PluginInspectorTab> =
        uiPlugins.filterIsInstance<PluginInspectorTabProviding>().mapNotNull { plugin ->
            runPluginHookSafely(null) { plugin.inspectorTab(logicalPath, this) }
        }

    fun mentionEntities(query: String): List<MentionEntity> =
        uiPlugins.filterIsInstance<PluginMentionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.mentionEntities(query, this) }
        }

    fun launcherCommands(): List<HostPluginLauncherCommand> {
        val seen = mutableSetOf<String>()
        val results = mutableListOf<HostPluginLauncherCommand>()
        for (plugin in uiPlugins.filterIsInstance<PluginLauncherCommandProviding>()) {
            val prefix = "${plugin.displayName}: "
            val commands = runPluginHookSafely(emptyList()) { plugin.launcherCommands(this) }
            for (cmd in commands) {
                val canonical = canonicalPluginCommandId(plugin.pluginId, cmd.id) ?: continue
                if (!seen.add(canonical)) continue
                val title = if (cmd.title.startsWith(prefix)) cmd.title else "$prefix${cmd.title}"
                results += HostPluginLauncherCommand(
                    pluginId = plugin.pluginId,
                    canonicalCommandId = canonical,
                    command = cmd.copy(title = title),
                )
            }
        }
        return results
    }

    fun pathOverflowActions(resourceKind: String, logicalPath: String): List<PluginPathOverflowAction> =
        uiPlugins.filterIsInstance<PluginPathOverflowActionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.pathOverflowActions(resourceKind, logicalPath, this) }
        }

    fun pathSettingsSections(resourceKind: String, logicalPath: String): List<PluginPathSettingsSection> =
        uiPlugins.filterIsInstance<PluginPathSettingsSectionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.pathSettingsSections(resourceKind, logicalPath, this) }
        }

    fun editorDecorations(logicalPath: String): List<PluginEditorDecoration> =
        uiPlugins.filterIsInstance<PluginEditorDecorationProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.editorDecorations(logicalPath, this) }
        }

    fun handleEditorDecorationTap(pluginId: String, decorationId: String, logicalPath: String) {
        val plugin = uiPlugins
            .filterIsInstance<PluginEditorDecorationProviding>()
            .firstOrNull { it.pluginId == pluginId }
            ?: return
        runPluginHookSafely(Unit) { plugin.onEditorDecorationTapped(decorationId, logicalPath, this) }
    }

    fun editorAnnotationCard(
        pluginId: String,
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? {
        val plugin = uiPlugins
            .filterIsInstance<PluginEditorDecorationProviding>()
            .firstOrNull { it.pluginId == pluginId }
            ?: return null
        return runPluginHookSafely(null) {
            plugin.editorAnnotationCard(decorationId, logicalPath, isFocused, this, onDismiss)
        }
    }

    fun editorOverlayView(
        overlay: PluginEditorOverlay,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? {
        val plugin = uiPlugins
            .filterIsInstance<PluginEditorOverlayProviding>()
            .firstOrNull { it.pluginId == overlay.pluginId }
            ?: return null
        return runPluginHookSafely(null) {
            plugin.editorOverlayView(overlay, this, onDismiss)
        }
    }

    fun editorSelectionActions(selection: PluginEditorSelection): List<PluginEditorSelectionAction> =
        uiPlugins.filterIsInstance<PluginEditorSelectionActionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.editorSelectionActions(selection, this) }
        }

    val computedPropertyDescriptors: List<PluginComputedPropertyDescriptor>
        get() = uiPlugins.filterIsInstance<PluginComputedPropertyProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.computedPropertyDescriptors }
        }

    fun computedPropertyDescriptors(pluginId: String): List<PluginComputedPropertyDescriptor> =
        uiPlugins.filterIsInstance<PluginComputedPropertyProviding>()
            .firstOrNull { it.pluginId == pluginId }
            ?.let { plugin -> runPluginHookSafely(emptyList()) { plugin.computedPropertyDescriptors } }
            .orEmpty()

    private fun syncComputedMetadataLifecycle(forceNotifyActive: Boolean) {
        for (plugin in uiPlugins.filterIsInstance<PluginComputedPropertyProviding>()) {
            val id = plugin.pluginId
            val peer = adapter?.activePeer
            val isEnabled = peer != null
            val wasActive = id in activeComputedMetadataPluginIds
            val groupId = adapter?.activeGroupId
            val sink = PluginMetadataSink { byLogicalPath ->
                if (adapter?.activeGroupId != groupId) return@PluginMetadataSink
                adapter?.replacePluginMetadata(groupId, peer, id, byLogicalPath)
            }
            if (isEnabled) {
                activeComputedMetadataPluginIds += id
                if (!wasActive || forceNotifyActive) {
                    runPluginHookSafely(Unit) {
                        plugin.onComputedMetadataLifecycleChanged(true, this, sink)
                    }
                }
            } else if (wasActive) {
                activeComputedMetadataPluginIds -= id
                runPluginHookSafely(Unit) {
                    plugin.onComputedMetadataLifecycleChanged(false, this, sink)
                }
                adapter?.replacePluginMetadata(groupId, peer, id, emptyMap())
            }
        }
    }

    // --- PluginHostContext Implementation ---

    override val activeGroupId: String? get() = adapter?.activeGroupId
    override val selectedLogicalPath: String? get() = adapter?.selectedLogicalPath
    override val groupMembers: List<PluginGroupMember> get() = adapter?.groupMembers.orEmpty()

    override fun setPluginLocalConfig(pluginId: String, configJson: String) {
        val peer = adapter?.activePeer ?: return
        try {
            peer.setPluginLocalConfig(pluginId, configJson)
        } catch (error: Throwable) {
            throw mapPluginTransportError(error)
        }
        val previouslyLoaded = _state.value.virtualChildrenByPath.keys.toList()
        _state.update { it.copy(virtualChildrenByPath = emptyMap()) }
        adapter?.onPluginStateChanged()
        for (path in previouslyLoaded) {
            loadVirtualChildrenIfNeeded(path)
        }
        bumpBlockHostRevision()
    }

    override suspend fun queryPlugin(pluginId: String, queryId: String, paramsJson: String): ByteArray {
        val peer = adapter?.activePeer ?: return ByteArray(0)
        return withContext(Dispatchers.IO) {
            try {
                peer.queryPlugin(pluginId, queryId, paramsJson)
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
    }

    override fun subscribePluginStream(
        pluginId: String,
        streamId: String,
        paramsJson: String,
    ): Flow<ULong> {
        val peer = adapter?.activePeer
            ?: return flow { throw PluginTransportException.Unavailable(pluginId) }
        return notesPeerRevisionFlow {
            peer.subscribePluginStream(pluginId, streamId, paramsJson, it)
        }.catch { error ->
            throw mapPluginTransportError(error)
        }
    }

    override fun pathExists(logicalPath: String): Boolean {
        val trimmed = logicalPath.trim()
        if (trimmed.isEmpty()) return false
        val normalized = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
        if (isKnownVirtualOrUnavailablePath(normalized)) return true
        return adapter?.pathExists(normalized) == true
    }

    override fun mountPoints(pluginId: String): List<PluginMountPoint> =
        _state.value.mountPoints.filter { it.pluginId == pluginId }

    override fun mountBindings(pluginId: String): List<PluginMountBinding> =
        _state.value.mounts.filter { it.pluginId == pluginId }

    override fun canonicalMountPath(path: String, relativeTo: String?): String = try {
        canonicalPluginMountPath(path, relativeTo)
    } catch (error: Throwable) {
        throw mapPluginTransportError(error)
    }

    override fun upsertMount(binding: PluginMountBinding) {
        val peer = checkNotNull(adapter?.activePeer) { "Open the group before creating a mount." }
        try {
            peer.upsertPluginMount(binding.toFfi())
        } catch (error: Throwable) {
            throw mapPluginTransportError(error)
        }
        refreshFromPeer()
    }

    override suspend fun saveMountOptions(
        expectedGroupId: String,
        pluginId: String,
        original: PluginMountBinding?,
        path: String?,
        editsJson: String,
    ): PluginMountBinding {
        check(activeGroupId == expectedGroupId) { "The active group changed. Reopen the mount editor." }
        val peer = checkNotNull(adapter?.activePeer) { "Open the group before editing a mount." }
        return try {
            mapBinding(peer.savePluginMountOptions(expectedGroupId, pluginId, original?.toFfi(), path, editsJson))
        } catch (error: Throwable) {
            throw mapPluginTransportError(error)
        } finally {
            refreshFromPeer()
        }
    }

    private fun PluginMountBinding.toFfi(): FfiMountBinding = FfiMountBinding(
        id = id,
        mountPath = mountPath,
        pattern = pattern,
        pluginId = pluginId,
        optionsJson = optionsJson,
        sourceToken = sourceToken,
    )

    override fun removeMount(id: String) {
        val peer = adapter?.activePeer ?: return
        try {
            peer.removePluginMount(id)
        } catch (error: Throwable) {
            throw mapPluginTransportError(error)
        }
        peer.nudgeSync()
        refreshFromPeer()
    }

    override fun upsertGroupMember(stableKey: String, name: String, detail: String?): PluginGroupMember =
        adapter?.upsertVirtualMember(stableKey, name, detail)
            ?: PluginGroupMember(id = stableKey, name = name, detail = detail)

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
        val page = withContext(Dispatchers.IO) {
            try {
                peer.listVirtualChildren(logicalPath, cursor, limit.toUInt())
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
        return PluginVirtualPage(
            nodes = page.nodes.map(::mapNode),
            nextCursor = page.nextCursor,
        )
    }

    override suspend fun readVirtualResource(logicalPath: String): PluginArtifactPayload {
        val peer = adapter?.activePeer
            ?: throw IllegalStateException("No active workspace peer")
        val payload = withContext(Dispatchers.IO) {
            try {
                peer.readVirtualResource(logicalPath)
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
        return mapPayload(payload)
    }

    override suspend fun invokeVirtualAction(
        logicalPath: String,
        actionId: String,
        payloadJson: String,
    ): PluginActionResult {
        val peer = adapter?.activePeer
            ?: return PluginActionResult(ok = false, message = "No active workspace")
        val result = withContext(Dispatchers.IO) {
            try {
                peer.invokeVirtualAction(logicalPath, actionId, payloadJson)
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
        return PluginActionResult(
            ok = true,
            message = result.message,
            updatedPayload = result.updatedPayload?.let(::mapPayload),
        )
    }

    override suspend fun pollVirtualDelta(
        logicalPath: String,
        sinceCursor: String?,
        timeoutMs: Int,
    ): PluginProviderDelta? {
        val peer = adapter?.activePeer ?: return null
        val delta = withContext(Dispatchers.IO) {
            try {
                peer.pollVirtualDelta(logicalPath, sinceCursor, timeoutMs.toUInt())
            } catch (error: Throwable) {
                throw mapPluginTransportError(error)
            }
        }
        return delta?.let {
            PluginProviderDelta(cursor = it.cursor, payload = it.payload?.let(::mapPayload))
        }
    }

    private fun mapPluginTransportError(error: Throwable): Throwable = when (error) {
        is PluginTransportException, is CancellationException -> error
        is FfiPluginError.NotFound -> PluginTransportException.Unavailable(error.detail, error)
        is FfiPluginError.Conflict -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginError.CapabilityDenied -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginError.InvalidConfig -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginError.InvalidAction -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginError.ProviderFailure -> PluginTransportException.ProviderFailure(error.detail, error)
        else -> error
    }

    override fun openPath(logicalPath: String) {
        adapter?.openPath(logicalPath)
    }

    fun bumpBlockHostRevision() {
        val rev = _blockHostRevision.incrementAndGet()
        _blockHostInvalidated.tryEmit(rev)
        invalidateEditorDecorations(null)
    }

    fun invalidateEditorDecorations(logicalPath: String?) {
        if (logicalPath != null) {
            val canonical = canonicalLogicalPath(logicalPath)
            editorDecorationRevisionsByPath[canonical] = allocateRevision()
            _editorDecorationsInvalidated.tryEmit(canonical)
        } else {
            editorDecorationRevisionsByPath.clear()
            wildcardEditorDecorationRevision = allocateRevision()
            _editorDecorationsInvalidated.tryEmit(null)
        }
    }

    fun notifyScopedNoteDataMutation(logicalPath: String, pluginId: String?) {
        val canonical = canonicalLogicalPath(logicalPath)
        val dataRev = allocateRevision()
        noteDataRevisionsByPath[canonical] = dataRev
        editorDecorationRevisionsByPath[canonical] = allocateRevision()
        _noteDataChanges.tryEmit(PluginNoteDataChange(canonical, pluginId, dataRev))
        _editorDecorationsInvalidated.tryEmit(canonical)
    }

    fun emitWildcardNoteDataChange(pluginId: String? = null) {
        val dataRev = allocateRevision()
        noteDataRevisionsByPath.clear()
        wildcardNoteDataRevision = dataRev
        editorDecorationRevisionsByPath.clear()
        wildcardEditorDecorationRevision = allocateRevision()
        _noteDataChanges.tryEmit(PluginNoteDataChange(null, pluginId, dataRev))
        _editorDecorationsInvalidated.tryEmit(null)
    }

    fun recordNoteContentChanges(logicalPaths: Collection<String>) {
        val seen = HashSet<String>(logicalPaths.size)
        for (rawPath in logicalPaths) {
            val canonical = canonicalLogicalPath(rawPath)
            if (!seen.add(canonical)) continue
            noteContentRevisionsByPath[canonical] = allocateRevision()
            _noteContentChanges.tryEmit(canonical)
        }
    }

    fun recordWildcardNoteContentChange() {
        noteContentRevisionsByPath.clear()
        wildcardNoteContentRevision = allocateRevision()
        _noteContentChanges.tryEmit(null)
    }

    companion object {
        private val IDENT_REGEX = Regex("^[a-z0-9_-]+$")

        internal fun canonicalLogicalPath(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || trimmed == "/") return "/"
            val withLeading = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
            val stripped = withLeading.trimEnd('/')
            return if (stripped.isEmpty()) "/" else stripped.lowercase(Locale.ROOT)
        }

        fun canonicalPluginCommandId(pluginId: String, localActionId: String): String? {
            val p = pluginId.trim()
            val a = localActionId.trim()
            if (p.isEmpty() || a.isEmpty() || '.' in a) return null
            if (!IDENT_REGEX.matches(p) || !IDENT_REGEX.matches(a)) return null
            return "plugin.$p.$a"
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

        private fun mapPayload(p: FfiArtifactPayload): PluginArtifactPayload = PluginArtifactPayload(
            resourceKind = p.resourceKind,
            contentType = p.contentType,
            bytes = p.bytes,
            cursor = p.cursor,
            readable = p.capabilities.readable,
            streamable = p.capabilities.streamable,
            writable = p.capabilities.writable,
        )
    }
}
