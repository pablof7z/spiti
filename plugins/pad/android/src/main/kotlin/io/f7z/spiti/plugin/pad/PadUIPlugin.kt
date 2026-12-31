package io.f7z.spiti.plugin.pad

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BorderColor
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Comment
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.extensionpoints.CommandRegistry
import io.f7z.spiti.extensionpoints.EditorExtension
import io.f7z.spiti.extensionpoints.ExtensionHost
import io.f7z.spiti.extensionpoints.PluginCommandOutcome
import io.f7z.spiti.extensionpoints.PluginEditorDecoration
import io.f7z.spiti.extensionpoints.PluginEditorDecorationStyle
import io.f7z.spiti.extensionpoints.PluginEditorOverlay
import io.f7z.spiti.extensionpoints.PluginEditorSelection
import io.f7z.spiti.extensionpoints.PluginEditorSelectionAction
import io.f7z.spiti.extensionpoints.PluginLauncherCommand
import io.f7z.spiti.extensionpoints.PluginPathOverflowAction
import io.f7z.spiti.extensionpoints.PluginScopedId
import io.f7z.spiti.extensionpoints.SpitiModule
import io.f7z.spiti.extensionpoints.SpitiPluginTheme
import io.f7z.spiti.extensionpoints.SpitiServices
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap

/**
 * Compiled Android UI plugin for Pad (highlights and document-anchored comments).
 * Targets the landed anchored-comments model (`0a70e793`): no Inspector tab, no hardcoded
 * Resolve/Reopen/Needs Reply workflow chrome, and async revision-guarded thread caching.
 */
class PadModule(
    private val makeStore: () -> PadStoreClient? = { null },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : SpitiModule {
    override val id: String = "pad"
    override val displayName: String = "Pad"

    override fun register(host: ExtensionHost) {
        val controller = PadUIPlugin(services = host.services, makeStore = makeStore, scope = scope)
        host.onWorkspaceAttached { controller.resetCache() }
        host.onShutdown { controller.resetCache() }
        host.editor.registerExtension(controller)
        host.chrome.registerPathOverflow { resourceKind, logicalPath ->
            controller.pathOverflowActions(resourceKind, logicalPath)
        }
        host.commands.register(
            CommandRegistry.Provider(
                moduleId = id,
                displayName = displayName,
                commands = { controller.launcherCommands() },
            ),
        )
    }
}

class PadUIPlugin(
    private val services: SpitiServices,
    private val makeStore: () -> PadStoreClient? = { null },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : EditorExtension {

    override val moduleId: String = "pad"
    val pluginId: String = "pad"
    val displayName: String = "Pad"

    private data class CacheKey(val contextId: Int, val logicalPath: String)
    private data class CacheEntry(val threads: List<PadThreadDto>, val loadedDocumentRevision: Int)

    private val threadCache = ConcurrentHashMap<CacheKey, CacheEntry>()
    private val inFlightLoads = ConcurrentHashMap<CacheKey, Job>()

    fun resetCache() {
        inFlightLoads.values.forEach { it.cancel() }
        inFlightLoads.clear()
        threadCache.clear()
    }

    override fun decorations(logicalPath: String): List<PluginEditorDecoration> =
        editorDecorations(logicalPath, services)

    override fun onDecorationTapped(decorationId: String, logicalPath: String) =
        onEditorDecorationTapped(decorationId, logicalPath, services)

    override fun annotationCard(
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? =
        editorAnnotationCard(decorationId, logicalPath, isFocused, services, onDismiss)

    override fun overlayView(
        overlay: PluginEditorOverlay,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? =
        editorOverlayView(overlay, services, onDismiss)

    override fun selectionActions(selection: PluginEditorSelection): List<PluginEditorSelectionAction> =
        editorSelectionActions(selection, services)

    fun pathOverflowActions(resourceKind: String, logicalPath: String): List<PluginPathOverflowAction> =
        pathOverflowActions(resourceKind, logicalPath, services)

    fun launcherCommands(): List<PluginLauncherCommand> =
        launcherCommands(services)

    fun editorDecorations(
        logicalPath: String,
        context: SpitiServices,
    ): List<PluginEditorDecoration> {
        val threads = cachedThreadsAndScheduleRefresh(logicalPath, context)
        return threads.mapNotNull { thread ->
            if (thread.resolvedAnchor.status == "orphaned") return@mapNotNull null
            val start = thread.resolvedAnchor.utf16Start ?: return@mapNotNull null
            val end = maxOf(start, thread.resolvedAnchor.utf16End ?: start)
            val style = if (start == end) {
                PluginEditorDecorationStyle.CaretMarker(Color(0xFFD97706))
            } else if (thread.isHighlight) {
                PluginEditorDecorationStyle.Highlight(Color(0x66FACC15))
            } else {
                PluginEditorDecorationStyle.Highlight(Color(0x55FB923C))
            }
            val label = thread.messages.firstOrNull()?.let { "Pad comment: ${it.body}" } ?: "Pad highlight"
            PluginEditorDecoration(
                id = thread.id,
                pluginId = pluginId,
                utf16Start = start,
                utf16EndExclusive = end,
                style = style,
                accessibilityLabel = label,
            )
        }
    }

    fun onEditorDecorationTapped(
        decorationId: String,
        logicalPath: String,
        context: SpitiServices,
    ) {
        context.editor.focusEditorDecoration(
            PluginScopedId(pluginId = pluginId, itemId = decorationId),
            logicalPath = logicalPath,
        )
    }

    fun editorSelectionActions(
        selection: PluginEditorSelection,
        context: SpitiServices,
    ): List<PluginEditorSelectionAction> {
        val commentTitle = if (selection.isCollapsed) "Comment Here" else "Comment on Selection"
        val commentAction = PluginEditorSelectionAction(
            id = "pad.comment-selection",
            title = commentTitle,
            icon = Icons.Default.Comment,
            perform = {
                context.editor.presentEditorOverlay(
                    PluginEditorOverlay(
                        pluginId = pluginId,
                        overlayId = "pad.new",
                        logicalPath = selection.logicalPath,
                        utf16Start = selection.utf16Start,
                        utf16EndExclusive = selection.utf16EndExclusive,
                    ),
                )
            },
        )
        if (selection.isCollapsed) return listOf(commentAction)
        val highlightAction = PluginEditorSelectionAction(
            id = "pad.highlight-selection",
            title = "Highlight",
            icon = Icons.Default.BorderColor,
            perform = {
                scope.launch {
                    createThread(
                        logicalPath = selection.logicalPath,
                        utf16Start = selection.utf16Start,
                        utf16End = selection.utf16EndExclusive,
                        body = null,
                        context = context,
                    )
                }
            },
        )
        return listOf(highlightAction, commentAction)
    }

    fun pathOverflowActions(
        resourceKind: String,
        logicalPath: String,
        context: SpitiServices,
    ): List<PluginPathOverflowAction> {
        if (resourceKind != "spiti.note") return emptyList()
        return listOf(
            PluginPathOverflowAction(
                id = "pad.annotations",
                title = "Annotations…",
                icon = Icons.Default.Comment,
                perform = { presentThreadsSheet(logicalPath, context) },
            ),
        )
    }

    fun launcherCommands(context: SpitiServices): List<PluginLauncherCommand> {
        val activePath = context.selectedLogicalPath ?: return emptyList()
        return listOf(
            PluginLauncherCommand(
                id = "comment",
                title = "Comment Here",
                subtitle = "Start an anchored comment thread on the current note",
                icon = Icons.Default.Comment,
                perform = {
                    val sel = context.editor.currentSelection?.takeIf { it.logicalPath == activePath }
                    context.editor.presentEditorOverlay(
                        PluginEditorOverlay(
                            pluginId = pluginId,
                            overlayId = "pad.new",
                            logicalPath = activePath,
                            utf16Start = sel?.utf16Start ?: 0,
                            utf16EndExclusive = sel?.utf16EndExclusive ?: 0,
                        ),
                    )
                    PluginCommandOutcome.Handled
                },
            ),
            PluginLauncherCommand(
                id = "annotations",
                title = "Annotations",
                subtitle = "Browse highlights and discussions on this note",
                icon = Icons.Default.BorderColor,
                perform = {
                    presentThreadsSheet(activePath, context)
                    PluginCommandOutcome.Handled
                },
            ),
        )
    }

    fun editorAnnotationCard(
        decorationId: String,
        logicalPath: String,
        isFocused: Boolean,
        context: SpitiServices,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit) {
        val threads = cachedThreadsAndScheduleRefresh(logicalPath, context)
        val match = threads.firstOrNull { it.id == decorationId }
        return {
            PadAnnotationCardView(
                plugin = this,
                threadId = decorationId,
                initialThread = match,
                logicalPath = logicalPath,
                isFocused = isFocused,
                context = context,
                onDismiss = onDismiss,
            )
        }
    }

    fun editorOverlayView(
        overlay: PluginEditorOverlay,
        context: SpitiServices,
        onDismiss: () -> Unit,
    ): (@Composable () -> Unit)? {
        if (overlay.overlayId != "pad.new") return null
        return {
            PadNewCommentCardView(
                plugin = this,
                overlay = overlay,
                context = context,
                onDismiss = onDismiss,
            )
        }
    }

    private fun presentThreadsSheet(logicalPath: String, context: SpitiServices) {
        context.presentSheet {
            PadThreadsSheetView(
                plugin = this,
                logicalPath = logicalPath,
                context = context,
            )
        }
    }

    private fun cachedThreadsAndScheduleRefresh(
        logicalPath: String,
        context: SpitiServices,
    ): List<PadThreadDto> {
        val key = CacheKey(System.identityHashCode(context), logicalPath)
        val currentRev = context.noteData.documentRevision(logicalPath)
        val entry = threadCache[key]
        if (entry != null && entry.loadedDocumentRevision == currentRev) {
            return entry.threads
        }
        scheduleRefresh(key, logicalPath, context)
        return entry?.threads.orEmpty()
    }

    private fun scheduleRefresh(
        key: CacheKey,
        logicalPath: String,
        context: SpitiServices,
    ) {
        if (inFlightLoads.containsKey(key)) return
        val job = scope.launch {
            try {
                while (true) {
                    val startRev = context.noteData.documentRevision(logicalPath)
                    val fetched = fetchThreads(logicalPath, context)
                    if (context.noteData.documentRevision(logicalPath) != startRev) {
                        continue
                    }
                    val prev = threadCache[key]?.threads
                    threadCache[key] = CacheEntry(fetched, startRev)
                    if (prev != fetched) {
                        context.editor.invalidateDecorations(logicalPath)
                    }
                    break
                }
            } finally {
                inFlightLoads.remove(key)
            }
        }
        inFlightLoads[key] = job
    }

    suspend fun refreshThreads(
        logicalPath: String,
        context: SpitiServices,
    ): List<PadThreadDto> {
        val key = CacheKey(System.identityHashCode(context), logicalPath)
        val startRev = context.noteData.documentRevision(logicalPath)
        val fetched = fetchThreads(logicalPath, context)
        val prev = threadCache[key]?.threads
        threadCache[key] = CacheEntry(fetched, startRev)
        if (prev != fetched) {
            context.editor.invalidateDecorations(logicalPath)
        }
        return fetched
    }

    suspend fun createThread(
        logicalPath: String,
        utf16Start: Int,
        utf16End: Int,
        body: String?,
        context: SpitiServices,
    ): Boolean {
        val store = makeStore() ?: return false
        val ok = runCatching {
            store.createThread(
                logicalPath = logicalPath,
                utf16Start = utf16Start,
                utf16End = utf16End,
                body = body,
                author = context.editor.currentUserName,
                role = "human",
            )
        }.isSuccess
        if (ok) {
            context.noteData.notifyLocalMutation(logicalPath, pluginId)
            refreshThreads(logicalPath, context)
            context.editor.invalidateDecorations(logicalPath)
        }
        return ok
    }

    suspend fun replyThread(
        logicalPath: String,
        threadId: String,
        body: String,
        context: SpitiServices,
    ): Boolean {
        val store = makeStore() ?: return false
        val ok = runCatching {
            store.replyThread(
                logicalPath = logicalPath,
                threadId = threadId,
                body = body,
                author = context.editor.currentUserName,
                role = "human",
            )
        }.isSuccess
        if (ok) {
            context.noteData.notifyLocalMutation(logicalPath, pluginId)
            refreshThreads(logicalPath, context)
            context.editor.invalidateDecorations(logicalPath)
        }
        return ok
    }

    suspend fun deleteThread(
        logicalPath: String,
        threadId: String,
        context: SpitiServices,
    ): Boolean {
        val store = makeStore() ?: return false
        val ok = runCatching {
            store.deleteThread(
                logicalPath = logicalPath,
                threadId = threadId,
                author = context.editor.currentUserName,
                role = "human",
            )
        }.isSuccess
        if (ok) {
            context.noteData.notifyLocalMutation(logicalPath, pluginId)
            refreshThreads(logicalPath, context)
            context.editor.invalidateDecorations(logicalPath)
        }
        return ok
    }

    private suspend fun fetchThreads(
        logicalPath: String,
        context: SpitiServices,
    ): List<PadThreadDto> {
        val store = makeStore() ?: return emptyList()
        return runCatching {
            store.listThreads(
                logicalPath = logicalPath,
                author = context.editor.currentUserName,
                role = "human",
            )
        }.getOrDefault(emptyList())
    }
}

@Composable
private fun PadAnnotationCardView(
    plugin: PadUIPlugin,
    threadId: String,
    initialThread: PadThreadDto?,
    logicalPath: String,
    isFocused: Boolean,
    context: SpitiServices,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var thread by remember(threadId, initialThread) { mutableStateOf(initialThread) }
    var replyText by remember(threadId) { mutableStateOf("") }
    var isSubmitting by remember(threadId) { mutableStateOf(false) }
    var errorMessage by remember(threadId) { mutableStateOf<String?>(null) }

    LaunchedEffect(threadId, thread == null) {
        if (thread == null) {
            val all = plugin.refreshThreads(logicalPath, context)
            thread = all.firstOrNull { it.id == threadId }
        }
    }

    Card(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("pad-annotation-card-$threadId"),
        border = BorderStroke(
            width = if (isFocused) 1.5.dp else 1.dp,
            color = if (isFocused) SpitiPluginTheme.PrimaryActionLight else MaterialTheme.colorScheme.outlineVariant,
        ),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val current = thread
            if (current == null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                    Text("Loading annotation…", style = MaterialTheme.typography.bodySmall)
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    if (current.resolvedAnchor.exact.isNotBlank()) {
                        Text(
                            text = "“${current.resolvedAnchor.exact}”",
                            style = MaterialTheme.typography.bodySmall,
                            fontStyle = FontStyle.Italic,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = if (isFocused) 3 else 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                    } else {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier.weight(1f),
                        ) {
                            Icon(
                                imageVector = Icons.Default.PushPin,
                                contentDescription = null,
                                modifier = Modifier.size(14.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Text(
                                text = "Anchored point",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    if (isFocused) {
                        IconButton(onClick = onDismiss, modifier = Modifier.size(24.dp)) {
                            Icon(Icons.Default.Close, contentDescription = "Dismiss annotation", modifier = Modifier.size(16.dp))
                        }
                    }
                }

                val visibleMessages = if (isFocused) current.messages else current.messages.take(1)
                for (msg in visibleMessages) {
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                text = msg.author,
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.SemiBold,
                            )
                            if (msg.role == "agent") {
                                Text(
                                    text = "Agent",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        SelectionContainer {
                            Text(
                                text = msg.body,
                                style = MaterialTheme.typography.bodyMedium,
                                maxLines = if (isFocused) Int.MAX_VALUE else 3,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }

                if (!isFocused && current.messages.size > 1) {
                    val extra = current.messages.size - 1
                    Text(
                        text = if (extra == 1) "+1 reply" else "+$extra replies",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                if (isFocused) {
                    val props = current.formattedMetadata()
                    if (props.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            for ((k, v) in props) {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Text(k, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(v, style = MaterialTheme.typography.labelSmall)
                                }
                            }
                        }
                    }
                    HorizontalDivider()
                    OutlinedTextField(
                        value = replyText,
                        onValueChange = {
                            replyText = it
                            errorMessage = null
                        },
                        placeholder = { Text(current.commentPrompt) },
                        modifier = Modifier.fillMaxWidth().testTag("pad-reply-input-$threadId"),
                        minLines = 1,
                        maxLines = 4,
                    )
                    errorMessage?.let { err ->
                        Text(err, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.End,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (current.isHighlight) {
                            TextButton(
                                enabled = !isSubmitting,
                                onClick = {
                                    isSubmitting = true
                                    scope.launch {
                                        val ok = plugin.deleteThread(
                                            logicalPath = logicalPath,
                                            threadId = current.id,
                                            context = context,
                                        )
                                        isSubmitting = false
                                        if (ok) onDismiss() else errorMessage = "Couldn’t remove highlight."
                                    }
                                },
                            ) {
                                Icon(Icons.Default.DeleteOutline, contentDescription = null, modifier = Modifier.size(16.dp))
                                Text("Remove Highlight", modifier = Modifier.padding(start = 4.dp))
                            }
                        }
                        Button(
                            enabled = !isSubmitting && replyText.trim().isNotEmpty(),
                            colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                            onClick = {
                                val trimmed = replyText.trim()
                                isSubmitting = true
                                scope.launch {
                                    val ok = plugin.replyThread(
                                        logicalPath = logicalPath,
                                        threadId = current.id,
                                        body = trimmed,
                                        context = context,
                                    )
                                    isSubmitting = false
                                    if (ok) {
                                        replyText = ""
                                        errorMessage = null
                                        val updated = plugin.refreshThreads(logicalPath, context)
                                        thread = updated.firstOrNull { it.id == current.id }
                                    } else {
                                        errorMessage = "Couldn’t save comment. Try again."
                                    }
                                }
                            },
                            modifier = Modifier.testTag("pad-reply-submit-$threadId"),
                        ) {
                            Text(current.commentAction)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PadNewCommentCardView(
    plugin: PadUIPlugin,
    overlay: PluginEditorOverlay,
    context: SpitiServices,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var commentText by remember { mutableStateOf("") }
    var isSubmitting by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(16.dp)
            .testTag("pad-new-comment-sheet"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = if (overlay.utf16Start >= overlay.utf16EndExclusive) "Comment at cursor" else "Comment on selection",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            TextButton(onClick = onDismiss, enabled = !isSubmitting) {
                Text("Cancel")
            }
        }
        OutlinedTextField(
            value = commentText,
            onValueChange = {
                commentText = it
                failed = false
            },
            placeholder = { Text("Write a comment…") },
            modifier = Modifier.fillMaxWidth().testTag("pad-new-comment-field"),
            minLines = 2,
            maxLines = 6,
        )
        if (failed) {
            Text(
                text = "Couldn’t save comment. Try again.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
        ) {
            Button(
                enabled = !isSubmitting && commentText.trim().isNotEmpty(),
                colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                onClick = {
                    val trimmed = commentText.trim()
                    isSubmitting = true
                    scope.launch {
                        val ok = plugin.createThread(
                            logicalPath = overlay.logicalPath,
                            utf16Start = overlay.utf16Start,
                            utf16End = overlay.utf16EndExclusive,
                            body = trimmed,
                            context = context,
                        )
                        isSubmitting = false
                        if (ok) onDismiss() else failed = true
                    }
                },
                modifier = Modifier.testTag("pad-new-comment-submit"),
            ) {
                Text("Comment")
            }
        }
    }
}

@Composable
private fun PadThreadsSheetView(
    plugin: PadUIPlugin,
    logicalPath: String,
    context: SpitiServices,
) {
    var threads by remember(logicalPath) { mutableStateOf<List<PadThreadDto>?>(null) }

    LaunchedEffect(logicalPath) {
        threads = plugin.refreshThreads(logicalPath, context)
        context.noteData.documentChanges(logicalPath).collect {
            threads = plugin.refreshThreads(logicalPath, context)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .testTag("pad-all-annotations-sheet"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Annotations",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
            )
            OutlinedButton(
                onClick = {
                    context.dismissSheet()
                    val sel = context.editor.currentSelection?.takeIf { it.logicalPath == logicalPath }
                    context.editor.presentEditorOverlay(
                        PluginEditorOverlay(
                            pluginId = plugin.pluginId,
                            overlayId = "pad.new",
                            logicalPath = logicalPath,
                            utf16Start = sel?.utf16Start ?: 0,
                            utf16EndExclusive = sel?.utf16EndExclusive ?: 0,
                        ),
                    )
                },
            ) {
                Text("New Comment")
            }
        }

        val loaded = threads
        when {
            loaded == null -> {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(24.dp),
                    horizontalArrangement = Arrangement.Center,
                ) {
                    CircularProgressIndicator()
                }
            }
            loaded.isEmpty() -> {
                Text(
                    text = "No highlights or comments on this note yet.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(vertical = 24.dp),
                )
            }
            else -> {
                LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    items(loaded, key = { it.id }) { thread ->
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    context.dismissSheet()
                                    val s = thread.resolvedAnchor.utf16Start
                                    val e = thread.resolvedAnchor.utf16End
                                    if (s != null && e != null) {
                                        context.editor.scrollToSourceRange(logicalPath, s, maxOf(s, e), true)
                                    }
                                    context.editor.focusEditorDecoration(
                                        PluginScopedId(plugin.pluginId, thread.id),
                                        logicalPath,
                                    )
                                },
                        ) {
                            PadAnnotationCardView(
                                plugin = plugin,
                                threadId = thread.id,
                                initialThread = thread,
                                logicalPath = logicalPath,
                                isFocused = false,
                                context = context,
                                onDismiss = {},
                            )
                        }
                    }
                }
            }
        }
        Spacer(modifier = Modifier.height(16.dp))
    }
}
