package io.f7z.spiti.extensionpoints

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Extension
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow

/** Shared visual constants exposed by Spiti+ to compiled Android feature modules. */
object SpitiPluginTheme {
    /** Hearth Terracotta primary action tint matching Spiti+'s brand accent (WCAG AA on Light). */
    val PrimaryActionLight = Color(0xFFA8491D)
    val PrimaryActionDark = Color(0xFFBC5626)
}

enum class PluginStatusTone {
    NEUTRAL,
    ACTIVE,
    WARNING,
    ERROR,
}

/** Materialized mount point owned by `NamespaceRouter`. */
data class PluginMountPoint(
    val mountId: String,
    val logicalPath: String,
    val parentLogicalPath: String,
    val title: String,
    val pluginId: String,
    val available: Boolean,
) {
    val id: String get() = "$mountId:$logicalPath"
}

data class PluginVirtualNode(
    val logicalPath: String,
    val relPath: String,
    val title: String,
    val resourceKind: String,
    val isContainer: Boolean,
    val icon: String? = null,
    val badgeText: String? = null,
    val statusTone: PluginStatusTone? = null,
) {
    val id: String get() = logicalPath
}

data class PluginVirtualPage(
    val nodes: List<PluginVirtualNode>,
    val nextCursor: String? = null,
)

enum class MentionSection(val title: String) {
    ACTIVE_EPHEMERAL("Active Agents"),
    PERMANENT("Permanent Agents"),
    PEOPLE("People"),
}

data class MentionEntity(
    val pluginId: String,
    val entityId: String,
    val handle: String,
    val displayName: String,
    val section: MentionSection,
    val statusText: String? = null,
    val statusTone: PluginStatusTone? = null,
) {
    val id: String get() = "$pluginId:$entityId"
    val referenceUri: String get() = "spiti-entity:$pluginId:$entityId"
}

/** Synced mount binding owned by `.settings.json` (`plugins.mounts`). */
data class PluginMountBinding(
    val id: String,
    val pluginId: String,
    val mountPath: String?,
    val pattern: String? = null,
    val optionsJson: String = "{}",
    val sourceToken: String? = null,
)

data class PluginLauncherPrompt(
    val scopePath: String?,
    val query: String,
    val selectQuery: Boolean = true,
    val verb: String,
)

sealed interface PluginCommandOutcome {
    data object Handled : PluginCommandOutcome
    data class PromptLauncher(val prompt: PluginLauncherPrompt) : PluginCommandOutcome
}

data class PluginLauncherCommand(
    val id: String,
    val title: String,
    val subtitle: String? = null,
    val icon: ImageVector = Icons.Default.Extension,
    val acceptsPathInput: Boolean = false,
    val perform: (input: String?) -> PluginCommandOutcome,
)

data class PluginPathOverflowAction(
    val id: String,
    val title: String,
    val icon: ImageVector = Icons.Default.Extension,
    val isSelected: Boolean = false,
    val perform: () -> Unit,
)

data class PluginPathSettingsSection(
    val id: String,
    val title: String,
    val icon: ImageVector = Icons.Default.Extension,
    val badgeText: String? = null,
    val content: @Composable () -> Unit,
)

data class PluginGroupMember(
    val id: String,
    val name: String,
    val detail: String? = null,
    val active: Boolean = true,
    val hidden: Boolean = false,
)

data class PluginAppSettingsEntry(
    val id: String,
    val title: String,
    val icon: ImageVector = Icons.Default.Extension,
    val content: @Composable () -> Unit,
)

data class PluginScopedId(
    val pluginId: String,
    val itemId: String,
) {
    val compositeKey: String get() = "$pluginId:$itemId"
}

sealed interface PluginEditorDecorationStyle {
    data class Highlight(val color: Color) : PluginEditorDecorationStyle
    data class CaretMarker(val color: Color) : PluginEditorDecorationStyle
}

data class PluginEditorDecoration(
    val id: String,
    val pluginId: String,
    val utf16Start: Int,
    val utf16EndExclusive: Int,
    val style: PluginEditorDecorationStyle,
    val accessibilityLabel: String,
)

data class PluginEditorOverlay(
    val pluginId: String,
    val overlayId: String,
    val logicalPath: String,
    val utf16Start: Int,
    val utf16EndExclusive: Int,
    val payloadJson: String = "{}",
)

data class PluginEditorSelection(
    val logicalPath: String,
    val utf16Start: Int,
    val utf16EndExclusive: Int,
    val selectedText: String,
) {
    val isCollapsed: Boolean get() = utf16Start >= utf16EndExclusive
}

enum class PluginComputedPropertyKind {
    BOOLEAN,
    TEXT,
}

data class PluginComputedPropertyDescriptor(
    val key: String,
    val label: String,
    val kind: PluginComputedPropertyKind,
)

data class PluginNoteMetadataField(
    val key: String,
    val label: String,
    val value: String,
)

fun interface PluginMetadataSink {
    fun replaceMetadata(byLogicalPath: Map<String, List<PluginNoteMetadataField>>)
}

data class PluginEditorSelectionAction(
    val id: String,
    val title: String,
    val icon: ImageVector = Icons.Default.Extension,
    val perform: () -> Unit,
)

/** Scoped change notification emitted when module-owned per-note data changes. */
data class PluginNoteDataChange(
    val logicalPath: String?,
    val pluginId: String?,
    val revision: Int,
)

/** Scoped per-path revision observation for note content and sidecar data. */
interface PluginNoteDataHost {
    fun dataRevision(logicalPath: String): Int
    fun documentRevision(logicalPath: String): Int
    fun changes(logicalPath: String, pluginId: String? = null): Flow<PluginNoteDataChange>
    fun documentChanges(logicalPath: String): Flow<Int>
    fun notifyLocalMutation(logicalPath: String, pluginId: String) {}
}

/** Focused sub-interface for editor selection, decorations, anchored overlays, and scroll-to-range. */
interface PluginEditorHost {
    val currentSelection: PluginEditorSelection?
    val currentUserName: String
    fun scrollToSourceRange(logicalPath: String, utf16Start: Int, utf16EndExclusive: Int, pulseHighlight: Boolean)
    fun invalidateDecorations(logicalPath: String)
    fun presentEditorOverlay(overlay: PluginEditorOverlay)
    fun focusEditorDecoration(key: PluginScopedId, logicalPath: String)
}

open class NoopPluginNoteDataHost : PluginNoteDataHost {
    override fun dataRevision(logicalPath: String): Int = 0
    override fun documentRevision(logicalPath: String): Int = 0
    override fun changes(logicalPath: String, pluginId: String?): Flow<PluginNoteDataChange> = emptyFlow()
    override fun documentChanges(logicalPath: String): Flow<Int> = emptyFlow()
}

open class NoopPluginEditorHost : PluginEditorHost {
    override val currentSelection: PluginEditorSelection? = null
    override val currentUserName: String = "User"
    override fun scrollToSourceRange(logicalPath: String, utf16Start: Int, utf16EndExclusive: Int, pulseHighlight: Boolean) {}
    override fun invalidateDecorations(logicalPath: String) {}
    override fun presentEditorOverlay(overlay: PluginEditorOverlay) {}
    override fun focusEditorDecoration(key: PluginScopedId, logicalPath: String) {}
}

/** Host-to-module transport errors preserving Rust `FfiPluginError` detail messages across the boundary. */
sealed class PluginTransportException(
    val detail: String,
    cause: Throwable? = null,
) : RuntimeException(detail, cause) {
    class Unavailable(detail: String, cause: Throwable? = null) : PluginTransportException(detail, cause)
    class ProviderFailure(detail: String, cause: Throwable? = null) : PluginTransportException(detail, cause)
}

/** Host workspace services exposed to compiled Android feature modules (zero JSON-RPC methods). */
interface SpitiServices {
    val activeGroupId: String? get() = null
    val selectedLogicalPath: String? get() = null
    val groupMembers: List<PluginGroupMember> get() = emptyList()
    val noteData: PluginNoteDataHost get() = NoopPluginNoteDataHost()
    val editor: PluginEditorHost get() = NoopPluginEditorHost()
    val localStore: SpitiLocalStore get() = SpitiLocalStore()

    fun pathExists(logicalPath: String): Boolean = false
    fun mountPoints(pluginId: String): List<PluginMountPoint> = emptyList()
    fun mountBindings(pluginId: String): List<PluginMountBinding> = emptyList()
    fun canonicalMountPath(path: String, relativeTo: String? = null): String = error("Mount editing is unavailable.")
    fun removeMount(id: String) {}
    fun upsertGroupMember(stableKey: String, name: String, detail: String?): PluginGroupMember =
        PluginGroupMember(id = stableKey, name = name, detail = detail)
    fun removeGroupMember(id: String) {}
    fun presentSheet(content: @Composable () -> Unit) {}
    fun dismissSheet() {}
    fun noteProperties(logicalPath: String): Map<String, String> = emptyMap()
    fun noteBindings(propertyKey: String): List<Pair<String, String>> = emptyList()
    suspend fun listVirtualChildren(logicalPath: String, cursor: String? = null, limit: Int = 100): PluginVirtualPage =
        PluginVirtualPage(emptyList(), null)
    fun openPath(logicalPath: String) {}
    fun refreshMounts() {}
}

// --- Contribution Registry (`SpitiExtensionPoints` Kotlin Mirror) ---

/** Single entry point for every first-party compiled Android feature module. */
interface SpitiModule {
    val id: String
    val displayName: String get() = id.replaceFirstChar { it.uppercase() }
    fun register(host: ExtensionHost)
}

/** Unified editor extension interface with default no-op implementations. */
interface EditorExtension {
    val moduleId: String
    fun decorations(logicalPath: String): List<PluginEditorDecoration> = emptyList()
    fun onDecorationTapped(decorationId: String, logicalPath: String) {}
    fun annotationCard(
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? = null
    fun overlayView(
        overlay: PluginEditorOverlay,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? = null
    fun selectionActions(selection: PluginEditorSelection): List<PluginEditorSelectionAction> = emptyList()
}

class CommandRegistry {
    data class Provider(
        val moduleId: String,
        val displayName: String,
        val commands: () -> List<PluginLauncherCommand>,
    )

    private val providers = mutableListOf<Provider>()

    fun register(provider: Provider) {
        providers.add(provider)
    }

    fun allProviders(): List<Provider> = providers.toList()
}

class EditorExtensionRegistry {
    private val extensions = mutableListOf<EditorExtension>()
    private val fencedBlocks = linkedMapOf<String, (language: String, source: String, noteLogicalPath: String) -> (@Composable () -> Unit)?>()
    private val mentionProviders = mutableListOf<(query: String) -> List<MentionEntity>>()

    fun registerExtension(ext: EditorExtension) {
        extensions.add(ext)
    }

    fun registerFencedBlock(
        languages: Set<String>,
        makeView: (language: String, source: String, noteLogicalPath: String) -> (@Composable () -> Unit)?,
    ) {
        for (lang in languages) {
            fencedBlocks[lang.trim().lowercase()] = makeView
        }
    }

    fun registerMentions(provider: (query: String) -> List<MentionEntity>) {
        mentionProviders.add(provider)
    }

    val registeredFenceLanguages: Set<String> get() = fencedBlocks.keys.toSet()

    fun makeFencedBlockView(language: String, source: String, noteLogicalPath: String): (@Composable () -> Unit)? =
        fencedBlocks[language.trim().lowercase()]?.invoke(language, source, noteLogicalPath)

    fun mentionEntities(query: String): List<MentionEntity> =
        mentionProviders.flatMap { runPluginHookSafely(emptyList()) { it(query) } }

    fun allExtensions(): List<EditorExtension> = extensions.toList()

    fun extension(moduleId: String): EditorExtension? = extensions.firstOrNull { it.moduleId == moduleId }
}

class ChromeRegistry {
    data class ComputedPropertyProvider(
        val moduleId: String,
        val descriptors: List<PluginComputedPropertyDescriptor>,
        val onLifecycleChanged: (enabled: Boolean, sink: PluginMetadataSink) -> Unit,
    )

    private val appSettingsProviders = mutableListOf<() -> PluginAppSettingsEntry?>()
    private val pathOverflowProviders = mutableListOf<(resourceKind: String, logicalPath: String) -> List<PluginPathOverflowAction>>()
    private val pathSettingsProviders = mutableListOf<(resourceKind: String, logicalPath: String) -> List<PluginPathSettingsSection>>()
    private val computedPropertyProviders = mutableListOf<ComputedPropertyProvider>()

    fun registerAppSettings(build: () -> PluginAppSettingsEntry?) {
        appSettingsProviders.add(build)
    }

    fun registerPathOverflow(build: (resourceKind: String, logicalPath: String) -> List<PluginPathOverflowAction>) {
        pathOverflowProviders.add(build)
    }

    fun registerPathSettings(build: (resourceKind: String, logicalPath: String) -> List<PluginPathSettingsSection>) {
        pathSettingsProviders.add(build)
    }

    fun registerComputedProperties(
        moduleId: String,
        descriptors: List<PluginComputedPropertyDescriptor>,
        onLifecycleChanged: (enabled: Boolean, sink: PluginMetadataSink) -> Unit,
    ) {
        computedPropertyProviders.add(ComputedPropertyProvider(moduleId, descriptors, onLifecycleChanged))
    }

    fun appSettingsEntries(): List<PluginAppSettingsEntry> =
        appSettingsProviders.mapNotNull { runPluginHookSafely(null) { it() } }

    fun pathOverflowActions(resourceKind: String, logicalPath: String): List<PluginPathOverflowAction> =
        pathOverflowProviders.flatMap { runPluginHookSafely(emptyList()) { it(resourceKind, logicalPath) } }

    fun pathSettingsSections(resourceKind: String, logicalPath: String): List<PluginPathSettingsSection> =
        pathSettingsProviders.flatMap { runPluginHookSafely(emptyList()) { it(resourceKind, logicalPath) } }

    fun allComputedPropertyProviders(): List<ComputedPropertyProvider> = computedPropertyProviders.toList()
}

class VirtualMountRegistry {
    private val resourceViews = linkedMapOf<String, (logicalPath: String) -> (@Composable () -> Unit)?>()
    private val mountEditors = linkedMapOf<
        String,
        (
            binding: PluginMountBinding?,
            suggestedMountPath: String?,
            onSaved: (PluginMountBinding) -> Unit,
            onCancel: () -> Unit,
        ) -> (@Composable () -> Unit)?,
    >()

    fun register(
        moduleId: String,
        resourceKinds: Map<String, (logicalPath: String) -> (@Composable () -> Unit)?>,
        makeMountEditor: (
            (
                binding: PluginMountBinding?,
                suggestedMountPath: String?,
                onSaved: (PluginMountBinding) -> Unit,
                onCancel: () -> Unit,
            ) -> (@Composable () -> Unit)?
        )? = null,
    ) {
        resourceViews.putAll(resourceKinds)
        if (makeMountEditor != null) {
            mountEditors[moduleId] = makeMountEditor
        }
    }

    fun makeResourceView(resourceKind: String, logicalPath: String): (@Composable () -> Unit)? =
        resourceViews[resourceKind]?.let { runPluginHookSafely(null) { it(logicalPath) } }

    fun makeMountEditorView(
        moduleId: String,
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSaved: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit)? =
        mountEditors[moduleId]?.let { runPluginHookSafely(null) { it(binding, suggestedMountPath, onSaved, onCancel) } }
}

/** Workspace-scoped flat contribution registry for compiled Android feature modules. */
class ExtensionHost(
    val services: SpitiServices,
) {
    val commands = CommandRegistry()
    val editor = EditorExtensionRegistry()
    val chrome = ChromeRegistry()
    val virtualMounts = VirtualMountRegistry()

    private val _registeredModules = mutableListOf<SpitiModule>()
    val registeredModules: List<SpitiModule> get() = _registeredModules.toList()

    private val attachHandlers = mutableListOf<() -> Unit>()
    private val shutdownHandlers = mutableListOf<() -> Unit>()
    var isShutDown: Boolean = false
        private set

    fun register(module: SpitiModule) {
        _registeredModules.add(module)
        module.register(this)
    }

    fun onWorkspaceAttached(handler: () -> Unit) {
        attachHandlers.add(handler)
    }

    fun notifyWorkspaceAttached() {
        if (isShutDown) return
        for (handler in attachHandlers) {
            runPluginHookSafely(Unit) { handler() }
        }
    }

    fun onShutdown(handler: () -> Unit) {
        shutdownHandlers.add(handler)
    }

    fun shutdown() {
        if (isShutDown) return
        isShutDown = true
        attachHandlers.clear()
        for (handler in shutdownHandlers) {
            runPluginHookSafely(Unit) { handler() }
        }
        shutdownHandlers.clear()
    }
}

/** Boundary-isolation wrapper so a throwing module hook never crashes the host app. */
inline fun <T> runPluginHookSafely(
    fallback: T,
    block: () -> T,
): T = try {
    block()
} catch (_: Throwable) {
    fallback
}
