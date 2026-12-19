package io.f7z.spiti.pluginkit

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Extension
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp

/** Shared visual constants exposed by Spiti+ to compiled Android UI plugins. */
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

data class PluginArtifactPayload(
    val resourceKind: String,
    val contentType: String,
    val bytes: ByteArray,
    val cursor: String? = null,
    val readable: Boolean = true,
    val streamable: Boolean = false,
    val writable: Boolean = false,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is PluginArtifactPayload) return false
        return resourceKind == other.resourceKind &&
            contentType == other.contentType &&
            bytes.contentEquals(other.bytes) &&
            cursor == other.cursor &&
            readable == other.readable &&
            streamable == other.streamable &&
            writable == other.writable
    }

    override fun hashCode(): Int {
        var result = resourceKind.hashCode()
        result = 31 * result + contentType.hashCode()
        result = 31 * result + bytes.contentHashCode()
        result = 31 * result + (cursor?.hashCode() ?: 0)
        result = 31 * result + readable.hashCode()
        result = 31 * result + streamable.hashCode()
        result = 31 * result + writable.hashCode()
        return result
    }
}

data class PluginActionResult(
    val ok: Boolean,
    val message: String? = null,
    val updatedPayload: PluginArtifactPayload? = null,
)

data class PluginProviderDelta(
    val cursor: String,
    val payload: PluginArtifactPayload? = null,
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

data class PluginInspectorTab(
    val id: String,
    val title: String,
    val icon: ImageVector = Icons.Default.Extension,
    val content: @Composable () -> Unit,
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

data class PluginTextAnchor(
    val startCursor: ByteArray,
    val endCursor: ByteArray,
    val exact: String,
    val prefix: String,
    val suffix: String,
    val hintUtf16Start: Int,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is PluginTextAnchor) return false
        return startCursor.contentEquals(other.startCursor) &&
            endCursor.contentEquals(other.endCursor) &&
            exact == other.exact &&
            prefix == other.prefix &&
            suffix == other.suffix &&
            hintUtf16Start == other.hintUtf16Start
    }

    override fun hashCode(): Int {
        var result = startCursor.contentHashCode()
        result = 31 * result + endCursor.contentHashCode()
        result = 31 * result + exact.hashCode()
        result = 31 * result + prefix.hashCode()
        result = 31 * result + suffix.hashCode()
        result = 31 * result + hintUtf16Start
        return result
    }
}

enum class PluginResolvedAnchorStatus {
    RESOLVED,
    FALLBACK,
    ORPHANED,
}

data class PluginResolvedTextAnchor(
    val status: PluginResolvedAnchorStatus,
    val utf16Start: Int?,
    val utf16End: Int?,
    val exact: String,
)

data class PluginNoteEntry(
    val key: String,
    val valueJson: String,
)

data class PluginNoteActionResult(
    val ok: Boolean,
    val payloadJson: String,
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

/** Focused sub-interface for per-note plugin CRDT storage and Loro `TextAnchor`s. */
interface PluginNoteDataHost {
    val dataRevision: Int
    val documentRevision: Int
    fun readEntries(logicalPath: String, pluginId: String): List<PluginNoteEntry>
    fun upsertEntry(logicalPath: String, pluginId: String, key: String, valueJson: String)
    fun deleteEntry(logicalPath: String, pluginId: String, key: String): Boolean
    fun createTextAnchor(logicalPath: String, utf16Start: Int, utf16End: Int): PluginTextAnchor
    fun resolveTextAnchors(logicalPath: String, anchors: List<PluginTextAnchor>): List<PluginResolvedTextAnchor>
    suspend fun invokeNoteAction(
        logicalPath: String,
        pluginId: String,
        actionId: String,
        payloadJson: String,
        author: String,
        role: String,
    ): PluginNoteActionResult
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
    override val dataRevision: Int = 0
    override val documentRevision: Int = 0
    override fun readEntries(logicalPath: String, pluginId: String): List<PluginNoteEntry> = emptyList()
    override fun upsertEntry(logicalPath: String, pluginId: String, key: String, valueJson: String) {}
    override fun deleteEntry(logicalPath: String, pluginId: String, key: String): Boolean = false
    override fun createTextAnchor(logicalPath: String, utf16Start: Int, utf16End: Int): PluginTextAnchor =
        PluginTextAnchor(ByteArray(0), ByteArray(0), "", "", "", utf16Start)
    override fun resolveTextAnchors(logicalPath: String, anchors: List<PluginTextAnchor>): List<PluginResolvedTextAnchor> = emptyList()
    override suspend fun invokeNoteAction(
        logicalPath: String,
        pluginId: String,
        actionId: String,
        payloadJson: String,
        author: String,
        role: String,
    ): PluginNoteActionResult = PluginNoteActionResult(ok = false, payloadJson = "{}")
}

open class NoopPluginEditorHost : PluginEditorHost {
    override val currentSelection: PluginEditorSelection? = null
    override val currentUserName: String = "User"
    override fun scrollToSourceRange(logicalPath: String, utf16Start: Int, utf16EndExclusive: Int, pulseHighlight: Boolean) {}
    override fun invalidateDecorations(logicalPath: String) {}
    override fun presentEditorOverlay(overlay: PluginEditorOverlay) {}
    override fun focusEditorDecoration(key: PluginScopedId, logicalPath: String) {}
}

/** Generic host capabilities exposed to compiled Android UI plugins (zero plugin-specific methods). */
interface PluginHostContext {
    val activeGroupId: String? get() = null
    val selectedLogicalPath: String? get() = null
    val groupMembers: List<PluginGroupMember> get() = emptyList()
    val noteData: PluginNoteDataHost get() = NoopPluginNoteDataHost()
    val editor: PluginEditorHost get() = NoopPluginEditorHost()
    val localStore: SpitiLocalStore get() = SpitiLocalStore()

    fun isPluginEnabled(pluginId: String): Boolean = false
    fun setPluginEnabled(pluginId: String, enabled: Boolean) {}
    fun setPluginLocalConfig(pluginId: String, configJson: String) {}
    suspend fun queryPlugin(pluginId: String, queryId: String, paramsJson: String): ByteArray = ByteArray(0)
    fun pathExists(logicalPath: String): Boolean = false
    fun mountPoints(pluginId: String): List<PluginMountPoint> = emptyList()
    fun mountBindings(pluginId: String): List<PluginMountBinding> = emptyList()
    fun canonicalMountPath(path: String, relativeTo: String? = null): String = error("Mount editing is unavailable.")
    fun upsertMount(binding: PluginMountBinding): Unit = error("Mount editing is unavailable.")
    suspend fun saveMountOptions(
        expectedGroupId: String,
        pluginId: String,
        original: PluginMountBinding?,
        path: String?,
        editsJson: String,
    ): PluginMountBinding = error("Mount editing is unavailable.")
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
    suspend fun readVirtualResource(logicalPath: String): PluginArtifactPayload =
        PluginArtifactPayload("", "text/plain", ByteArray(0))
    suspend fun invokeVirtualAction(logicalPath: String, actionId: String, payloadJson: String): PluginActionResult =
        PluginActionResult(ok = false)
    suspend fun pollVirtualDelta(logicalPath: String, sinceCursor: String?, timeoutMs: Int): PluginProviderDelta? = null
    fun openPath(logicalPath: String) {}
}

/**
 * Root UI interface implemented by every compiled Android plugin module.
 *
 * Plugins implement `SpitiUIPlugin` for identity, host attachment, and per-group
 * Settings, and opt into additional host surfaces by implementing any of the 12
 * capability interfaces below (mirroring `e4a8be12` on iOS/Mac).
 *
 * **Main-thread non-blocking contract (`cf94740e`):** Synchronous contribution hooks
 * (`editorDecorations`, `mentionEntities`, `launcherCommands`, `inspectorTab`,
 * `pathOverflowActions`, `pathSettingsSections`) execute on the main thread and may
 * be called on typing or navigation hot paths. Implementations MUST stay bounded to
 * fast in-memory lookups — never perform blocking I/O, synchronous Rust FFI, or heavy
 * JSON decoding on the main thread.
 */
interface SpitiUIPlugin {
    val pluginId: String
    val displayName: String get() = pluginId.replaceFirstChar { it.uppercase() }

    fun onHostAttached(context: PluginHostContext) {}

    fun appSettingsEntry(context: PluginHostContext): PluginAppSettingsEntry? =
        PluginAppSettingsEntry(
            id = pluginId,
            title = displayName,
            icon = Icons.Default.Extension,
            content = {
                PluginDefaultSettingsView(
                    pluginId = pluginId,
                    displayName = displayName,
                    context = context,
                )
            },
        )
}

// --- 12 Opt-In Capability Interfaces (exact parity with SpitiPlugin.swift `e4a8be12`) ---

/** 1. Rendering virtual resources owned by a plugin. */
interface PluginResourceProviding : SpitiUIPlugin {
    fun makeResourceView(
        resourceKind: String,
        logicalPath: String,
        context: PluginHostContext,
    ): (@Composable () -> Unit)?
}

/** 2. Supplying a custom mount editor sheet for a plugin's mounts. */
interface PluginMountEditorProviding : SpitiUIPlugin {
    fun makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: PluginHostContext,
        onSaved: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit)?
}

/** 3. Registering and rendering fenced code blocks in notes. */
interface PluginFencedBlockProviding : SpitiUIPlugin {
    val registeredFenceLanguages: Set<String>

    fun makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: PluginHostContext,
    ): (@Composable () -> Unit)?
}

/** 4. Contributing a tab to the native path Inspector. */
interface PluginInspectorTabProviding : SpitiUIPlugin {
    fun inspectorTab(
        logicalPath: String,
        context: PluginHostContext,
    ): PluginInspectorTab?
}

/** 5. Contributing `@`-mention autocomplete entities. */
interface PluginMentionProviding : SpitiUIPlugin {
    fun mentionEntities(query: String, context: PluginHostContext): List<MentionEntity>
}

/** 6. Contributing commands to the unified command palette / launcher. */
interface PluginLauncherCommandProviding : SpitiUIPlugin {
    fun launcherCommands(context: PluginHostContext): List<PluginLauncherCommand>
}

/** 7. Contributing actions to the host path overflow menu. */
interface PluginPathOverflowActionProviding : SpitiUIPlugin {
    fun pathOverflowActions(
        resourceKind: String,
        logicalPath: String,
        context: PluginHostContext,
    ): List<PluginPathOverflowAction>
}

/** 8. Contributing sections to the unified Path Property Sheet. */
interface PluginPathSettingsSectionProviding : SpitiUIPlugin {
    fun pathSettingsSections(
        resourceKind: String,
        logicalPath: String,
        context: PluginHostContext,
    ): List<PluginPathSettingsSection>
}

/** 9. Painting non-destructive inline editor decorations, handling taps, and rendering margin annotation cards. */
interface PluginEditorDecorationProviding : SpitiUIPlugin {
    fun editorDecorations(
        logicalPath: String,
        context: PluginHostContext,
    ): List<PluginEditorDecoration>

    fun onEditorDecorationTapped(
        decorationId: String,
        logicalPath: String,
        context: PluginHostContext,
    ) {}

    fun editorAnnotationCard(
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        context: PluginHostContext,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? = null
}

/** 10. Rendering anchored editor overlays (for example, new-comment composer sheets/popovers). */
interface PluginEditorOverlayProviding : SpitiUIPlugin {
    fun editorOverlayView(
        overlay: PluginEditorOverlay,
        context: PluginHostContext,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)?
}

/** 11. Contributing contextual actions to the native editor selection menu. */
interface PluginEditorSelectionActionProviding : SpitiUIPlugin {
    fun editorSelectionActions(
        selection: PluginEditorSelection,
        context: PluginHostContext,
    ): List<PluginEditorSelectionAction>
}

/** 12. Declaring read-only plugin-computed note properties and pushing live values via `PluginMetadataSink`. */
interface PluginComputedPropertyProviding : SpitiUIPlugin {
    val computedPropertyDescriptors: List<PluginComputedPropertyDescriptor>

    fun onComputedMetadataLifecycleChanged(
        enabled: Boolean,
        context: PluginHostContext,
        sink: PluginMetadataSink,
    )
}

/** Boundary-isolation wrapper (`cf94740e`) so a throwing plugin hook never crashes the host app. */
inline fun <T> runPluginHookSafely(
    fallback: T,
    block: () -> T,
): T = try {
    block()
} catch (_: Throwable) {
    fallback
}

/** Default per-group enable/disable Settings UI provided to any `SpitiUIPlugin` without a custom view. */
@Composable
fun PluginDefaultSettingsView(
    pluginId: String,
    displayName: String,
    context: PluginHostContext,
    modifier: Modifier = Modifier,
) {
    var enabledInGroup by remember(pluginId) { mutableStateOf(context.isPluginEnabled(pluginId)) }
    var errorMessage by remember(pluginId) { mutableStateOf<String?>(null) }

    LaunchedEffect(pluginId, context.isPluginEnabled(pluginId)) {
        enabledInGroup = context.isPluginEnabled(pluginId)
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Card(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = "Enable $displayName in this Group",
                        style = MaterialTheme.typography.titleMedium,
                    )
                    Text(
                        text = if (enabledInGroup) "Enabled for the active group" else "Disabled by default in each group",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(
                    checked = enabledInGroup,
                    onCheckedChange = { next ->
                        try {
                            context.setPluginEnabled(pluginId, next)
                            enabledInGroup = context.isPluginEnabled(pluginId)
                            errorMessage = null
                        } catch (e: Throwable) {
                            errorMessage = e.message ?: "Failed to update plugin setting"
                            enabledInGroup = context.isPluginEnabled(pluginId)
                        }
                    },
                    modifier = Modifier.testTag("$pluginId-settings-enable-toggle"),
                )
            }
        }
        errorMessage?.let { msg ->
            Text(
                text = msg,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
            )
        }
    }
}
