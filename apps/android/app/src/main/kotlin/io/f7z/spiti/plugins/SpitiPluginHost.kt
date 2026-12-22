package io.f7z.spiti.plugins

import androidx.compose.runtime.Composable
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
import io.f7z.spiti.pluginkit.PluginNoteDataHost
import io.f7z.spiti.pluginkit.PluginNoteEntry
import io.f7z.spiti.pluginkit.PluginNoteMetadataField
import io.f7z.spiti.pluginkit.PluginPathOverflowAction
import io.f7z.spiti.pluginkit.PluginPathOverflowActionProviding
import io.f7z.spiti.pluginkit.PluginPathSettingsSection
import io.f7z.spiti.pluginkit.PluginPathSettingsSectionProviding
import io.f7z.spiti.pluginkit.PluginProviderDelta
import io.f7z.spiti.pluginkit.PluginResolvedAnchorStatus
import io.f7z.spiti.pluginkit.PluginResolvedTextAnchor
import io.f7z.spiti.pluginkit.PluginResourceProviding
import io.f7z.spiti.pluginkit.PluginScopedId
import io.f7z.spiti.pluginkit.PluginStatusTone
import io.f7z.spiti.pluginkit.PluginTextAnchor
import io.f7z.spiti.pluginkit.PluginVirtualNode
import io.f7z.spiti.pluginkit.PluginVirtualPage
import io.f7z.spiti.pluginkit.SpitiLocalStore
import io.f7z.spiti.pluginkit.SpitiUIPlugin
import io.f7z.spiti.pluginkit.runPluginHookSafely
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiArtifactPayload
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiPluginDescriptor
import uniffi.notes_peer.FfiResolvedAnchorStatus
import uniffi.notes_peer.FfiResolvedPath
import uniffi.notes_peer.FfiStatusTone
import uniffi.notes_peer.FfiTextAnchor
import uniffi.notes_peer.FfiVirtualNode
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.canonicalPluginMountPath

data class PluginHostState(
    val enabledPluginIds: Set<String> = emptySet(),
    val compiledPluginIds: Set<String> = emptySet(),
    val compiledDisplayNames: Map<String, String> = emptyMap(),
    val mountPoints: List<PluginMountPoint> = emptyList(),
    val mounts: List<PluginMountBinding> = emptyList(),
    val virtualChildrenByPath: Map<String, List<PluginVirtualNode>> = emptyMap(),
    val noteDataRevision: Int = 0,
    val documentRevision: Int = 0,
    val editorDecorationsRevision: Int = 0,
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

    private var adapter: PluginHostStoreAdapter? = null
    private var lastPeerIdentity: Int? = null
    private val activeComputedMetadataPluginIds = mutableSetOf<String>()

    var editorSelectionProvider: (() -> PluginEditorSelection?)? = null
    var scrollToSourceRangeHandler: ((String, Int, Int, Boolean) -> Unit)? = null

    private val noteDataBridge = object : PluginNoteDataHost {
        override val dataRevision: Int get() = _state.value.noteDataRevision
        override val documentRevision: Int get() = _state.value.documentRevision

        override fun readEntries(logicalPath: String, pluginId: String): List<PluginNoteEntry> {
            val peer = adapter?.activePeer ?: return emptyList()
            return peer.readPluginNoteEntries(logicalPath, pluginId).map {
                PluginNoteEntry(key = it.key, valueJson = it.valueJson)
            }
        }

        override fun upsertEntry(logicalPath: String, pluginId: String, key: String, valueJson: String) {
            val peer = adapter?.activePeer ?: return
            peer.upsertPluginNoteEntry(logicalPath, pluginId, key, valueJson)
            bumpNoteDataRevision()
        }

        override fun deleteEntry(logicalPath: String, pluginId: String, key: String): Boolean {
            val peer = adapter?.activePeer ?: return false
            val deleted = peer.deletePluginNoteEntry(logicalPath, pluginId, key)
            if (deleted) bumpNoteDataRevision()
            return deleted
        }

        override fun createTextAnchor(logicalPath: String, utf16Start: Int, utf16End: Int): PluginTextAnchor {
            val peer = adapter?.activePeer
                ?: throw IllegalStateException("No active workspace peer")
            val a = peer.createTextAnchor(logicalPath, utf16Start.toUInt(), utf16End.toUInt())
            return PluginTextAnchor(
                startCursor = a.startCursor,
                endCursor = a.endCursor,
                exact = a.exact,
                prefix = a.prefix,
                suffix = a.suffix,
                hintUtf16Start = a.hintUtf16Start.toInt(),
            )
        }

        override fun resolveTextAnchors(
            logicalPath: String,
            anchors: List<PluginTextAnchor>,
        ): List<PluginResolvedTextAnchor> {
            val peer = adapter?.activePeer ?: return emptyList()
            val ffiAnchors = anchors.map {
                FfiTextAnchor(
                    startCursor = it.startCursor,
                    endCursor = it.endCursor,
                    exact = it.exact,
                    prefix = it.prefix,
                    suffix = it.suffix,
                    hintUtf16Start = it.hintUtf16Start.toUInt(),
                )
            }
            return peer.resolveTextAnchors(logicalPath, ffiAnchors).map {
                PluginResolvedTextAnchor(
                    status = when (it.status) {
                        FfiResolvedAnchorStatus.RESOLVED -> PluginResolvedAnchorStatus.RESOLVED
                        FfiResolvedAnchorStatus.FALLBACK -> PluginResolvedAnchorStatus.FALLBACK
                        FfiResolvedAnchorStatus.ORPHANED -> PluginResolvedAnchorStatus.ORPHANED
                    },
                    utf16Start = it.utf16Start?.toInt(),
                    utf16End = it.utf16End?.toInt(),
                    exact = it.exact,
                )
            }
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
                peer.invokePluginNoteAction(logicalPath, pluginId, actionId, payloadJson, author, role)
            }
            if (result.didMutate) {
                bumpNoteDataRevision()
            }
            return PluginNoteActionResult(ok = result.ok, payloadJson = result.payloadJson)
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
            bumpEditorDecorationsRevision()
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
                    bumpEditorDecorationsRevision()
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
                    enabledPluginIds = emptySet(),
                    compiledPluginIds = emptySet(),
                    compiledDisplayNames = emptyMap(),
                    mountPoints = emptyList(),
                    mounts = emptyList(),
                    virtualChildrenByPath = emptyMap(),
                    editorDecorationsRevision = it.editorDecorationsRevision + 1,
                )
            }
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
        val cfg = runCatching { peer.pluginGroupConfig() }.getOrNull()
        val enabledIds = cfg?.enabled?.toSet().orEmpty()
        val mountBindings = cfg?.mounts?.map(::mapBinding).orEmpty()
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
            // Drop cached virtual children for mounts whose plugin is no longer enabled.
            val enabledMountPrefixes = mountPointNodes
                .filter { it.available }
                .map { it.logicalPath.lowercase() }
            val filteredChildren = prev.virtualChildrenByPath.filterKeys { path ->
                val lower = path.lowercase()
                enabledMountPrefixes.any { prefix -> lower == prefix || lower.startsWith("$prefix/") }
            }
            prev.copy(
                enabledPluginIds = enabledIds,
                compiledPluginIds = descriptors.map { it.id }.toSet(),
                compiledDisplayNames = descriptors.associate { it.id to it.displayName },
                mountPoints = mountPointNodes,
                mounts = mountBindings,
                virtualChildrenByPath = filteredChildren,
                noteDataRevision = prev.noteDataRevision + 1,
                documentRevision = prev.documentRevision + 1,
                editorDecorationsRevision = prev.editorDecorationsRevision + 1,
            )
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

    val enabledUIPlugins: List<SpitiUIPlugin>
        get() {
            val enabled = _state.value.enabledPluginIds
            return uiPlugins.filter { it.pluginId in enabled }
        }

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
        for (plugin in enabledUIPlugins.filterIsInstance<PluginResourceProviding>()) {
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
        get() = enabledUIPlugins
            .filterIsInstance<PluginFencedBlockProviding>()
            .flatMap { plugin ->
                runPluginHookSafely(emptySet()) { plugin.registeredFenceLanguages }
            }
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }
            .toSet()

    fun makeFencedBlockView(language: String, source: String, noteLogicalPath: String): (@Composable () -> Unit)? {
        val lower = language.trim().lowercase()
        for (plugin in enabledUIPlugins.filterIsInstance<PluginFencedBlockProviding>()) {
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
        enabledUIPlugins.filterIsInstance<PluginInspectorTabProviding>().mapNotNull { plugin ->
            runPluginHookSafely(null) { plugin.inspectorTab(logicalPath, this) }
        }

    fun mentionEntities(query: String): List<MentionEntity> =
        enabledUIPlugins.filterIsInstance<PluginMentionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.mentionEntities(query, this) }
        }

    fun launcherCommands(): List<HostPluginLauncherCommand> {
        val seen = mutableSetOf<String>()
        val results = mutableListOf<HostPluginLauncherCommand>()
        for (plugin in enabledUIPlugins.filterIsInstance<PluginLauncherCommandProviding>()) {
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
        enabledUIPlugins.filterIsInstance<PluginPathOverflowActionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.pathOverflowActions(resourceKind, logicalPath, this) }
        }

    fun pathSettingsSections(resourceKind: String, logicalPath: String): List<PluginPathSettingsSection> =
        enabledUIPlugins.filterIsInstance<PluginPathSettingsSectionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.pathSettingsSections(resourceKind, logicalPath, this) }
        }

    fun editorDecorations(logicalPath: String): List<PluginEditorDecoration> =
        enabledUIPlugins.filterIsInstance<PluginEditorDecorationProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.editorDecorations(logicalPath, this) }
        }

    fun handleEditorDecorationTap(pluginId: String, decorationId: String, logicalPath: String) {
        val plugin = enabledUIPlugins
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
        val plugin = enabledUIPlugins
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
        val plugin = enabledUIPlugins
            .filterIsInstance<PluginEditorOverlayProviding>()
            .firstOrNull { it.pluginId == overlay.pluginId }
            ?: return null
        return runPluginHookSafely(null) {
            plugin.editorOverlayView(overlay, this, onDismiss)
        }
    }

    fun editorSelectionActions(selection: PluginEditorSelection): List<PluginEditorSelectionAction> =
        enabledUIPlugins.filterIsInstance<PluginEditorSelectionActionProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.editorSelectionActions(selection, this) }
        }

    val computedPropertyDescriptors: List<PluginComputedPropertyDescriptor>
        get() = enabledUIPlugins.filterIsInstance<PluginComputedPropertyProviding>().flatMap { plugin ->
            runPluginHookSafely(emptyList()) { plugin.computedPropertyDescriptors }
        }

    fun computedPropertyDescriptors(pluginId: String): List<PluginComputedPropertyDescriptor> =
        enabledUIPlugins.filterIsInstance<PluginComputedPropertyProviding>()
            .firstOrNull { it.pluginId == pluginId }
            ?.let { plugin -> runPluginHookSafely(emptyList()) { plugin.computedPropertyDescriptors } }
            .orEmpty()

    private fun syncComputedMetadataLifecycle(forceNotifyActive: Boolean) {
        for (plugin in uiPlugins.filterIsInstance<PluginComputedPropertyProviding>()) {
            val id = plugin.pluginId
            val peer = adapter?.activePeer
            val isEnabled = isPluginEnabled(id) && peer != null
            val wasActive = id in activeComputedMetadataPluginIds
            val groupId = adapter?.activeGroupId
            val sink = PluginMetadataSink { byLogicalPath ->
                if (!isPluginEnabled(id) || adapter?.activeGroupId != groupId) return@PluginMetadataSink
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

    override fun isPluginEnabled(pluginId: String): Boolean = pluginId in _state.value.enabledPluginIds

    override fun setPluginEnabled(pluginId: String, enabled: Boolean) {
        val peer = adapter?.activePeer ?: return
        peer.setPluginEnabled(pluginId, enabled)
        peer.nudgeSync()
        refreshFromPeer()
    }

    override fun setPluginLocalConfig(pluginId: String, configJson: String) {
        val peer = adapter?.activePeer ?: return
        peer.setPluginLocalConfig(pluginId, configJson)
        val previouslyLoaded = _state.value.virtualChildrenByPath.keys.toList()
        _state.update { it.copy(virtualChildrenByPath = emptyMap()) }
        adapter?.onPluginStateChanged()
        for (path in previouslyLoaded) {
            loadVirtualChildrenIfNeeded(path)
        }
        bumpEditorDecorationsRevision()
    }

    override suspend fun queryPlugin(pluginId: String, queryId: String, paramsJson: String): ByteArray {
        val peer = adapter?.activePeer ?: return ByteArray(0)
        return withContext(Dispatchers.IO) {
            peer.queryPlugin(pluginId, queryId, paramsJson)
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

    override fun canonicalMountPath(path: String, relativeTo: String?): String =
        canonicalPluginMountPath(path, relativeTo)

    override fun upsertMount(binding: PluginMountBinding) {
        val peer = checkNotNull(adapter?.activePeer) { "Open the group before creating a mount." }
        peer.upsertPluginMount(binding.toFfi())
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
        peer.removePluginMount(id)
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
            peer.listVirtualChildren(logicalPath, cursor, limit.toUInt())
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
            peer.readVirtualResource(logicalPath)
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
            peer.invokeVirtualAction(logicalPath, actionId, payloadJson)
        }
        return PluginActionResult(
            ok = result.ok,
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
            peer.pollVirtualDelta(logicalPath, sinceCursor, timeoutMs.toUInt())
        }
        return delta?.let {
            PluginProviderDelta(cursor = it.cursor, payload = it.payload?.let(::mapPayload))
        }
    }

    override fun openPath(logicalPath: String) {
        adapter?.openPath(logicalPath)
    }

    fun bumpNoteDataRevision() {
        _state.update {
            it.copy(
                noteDataRevision = it.noteDataRevision + 1,
                editorDecorationsRevision = it.editorDecorationsRevision + 1,
            )
        }
    }

    fun bumpEditorDecorationsRevision() {
        _state.update { it.copy(editorDecorationsRevision = it.editorDecorationsRevision + 1) }
    }

    companion object {
        private val IDENT_REGEX = Regex("^[a-z0-9_-]+$")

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
