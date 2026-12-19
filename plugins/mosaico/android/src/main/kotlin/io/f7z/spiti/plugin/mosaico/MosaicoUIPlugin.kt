package io.f7z.spiti.plugin.mosaico

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.Hub
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.pluginkit.MentionEntity
import io.f7z.spiti.pluginkit.MentionSection
import io.f7z.spiti.pluginkit.PluginAppSettingsEntry
import io.f7z.spiti.pluginkit.PluginCommandOutcome
import io.f7z.spiti.pluginkit.PluginComputedPropertyDescriptor
import io.f7z.spiti.pluginkit.PluginComputedPropertyKind
import io.f7z.spiti.pluginkit.PluginComputedPropertyProviding
import io.f7z.spiti.pluginkit.PluginFencedBlockProviding
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginLauncherCommand
import io.f7z.spiti.pluginkit.PluginLauncherCommandProviding
import io.f7z.spiti.pluginkit.PluginMentionProviding
import io.f7z.spiti.pluginkit.PluginMetadataSink
import io.f7z.spiti.pluginkit.PluginMountBinding
import io.f7z.spiti.pluginkit.PluginMountEditorProviding
import io.f7z.spiti.pluginkit.PluginNoteMetadataField
import io.f7z.spiti.pluginkit.PluginResourceProviding
import io.f7z.spiti.pluginkit.PluginStatusTone
import io.f7z.spiti.pluginkit.PluginVirtualNode
import io.f7z.spiti.pluginkit.SpitiLocalStore
import io.f7z.spiti.pluginkit.SpitiPluginTheme
import io.f7z.spiti.pluginkit.SpitiUIPlugin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.UUID

/**
 * Compiled Android UI plugin for Mosaico (`plugins/mosaico/android`).
 * Implements 6 opt-in capabilities: Resource views (channels, sessions, roster, indexes),
 * Mount editor, Fenced `mosaico` block, `@`-mentions, Launcher commands, and
 * `mosaico:unanswered-questions` computed metadata.
 */
class MosaicoUIPlugin(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) : SpitiUIPlugin,
    PluginResourceProviding,
    PluginMountEditorProviding,
    PluginFencedBlockProviding,
    PluginMentionProviding,
    PluginLauncherCommandProviding,
    PluginComputedPropertyProviding {

    override val pluginId: String = "mosaico"
    override val displayName: String = "Mosaico"
    override val registeredFenceLanguages: Set<String> = setOf("mosaico")

    override val computedPropertyDescriptors: List<PluginComputedPropertyDescriptor> = listOf(
        PluginComputedPropertyDescriptor(
            key = UNANSWERED_QUESTIONS_PROPERTY_KEY,
            label = "Unanswered Questions",
            kind = PluginComputedPropertyKind.BOOLEAN,
        ),
    )

    @Volatile
    private var cachedMentions: List<MentionEntity> = emptyList()
    private var rosterJob: Job? = null
    private var metadataJob: Job? = null

    override fun onHostAttached(context: PluginHostContext) {
        val configJson = buildLocalConfigJson(context.localStore)
        runCatching { context.setPluginLocalConfig(pluginId, configJson) }
    }

    override fun appSettingsEntry(context: PluginHostContext): PluginAppSettingsEntry =
        PluginAppSettingsEntry(
            id = pluginId,
            title = displayName,
            icon = Icons.Default.Hub,
            content = { MosaicoSettingsView(plugin = this, context = context) },
        )

    override fun makeResourceView(
        resourceKind: String,
        logicalPath: String,
        context: PluginHostContext,
    ): (@Composable () -> Unit)? = when (resourceKind) {
        "mosaico.channel" -> {
            { MosaicoChannelView(logicalPath = logicalPath, context = context) }
        }
        "mosaico.session" -> {
            { MosaicoSessionView(logicalPath = logicalPath, context = context) }
        }
        "mosaico.roster" -> {
            { MosaicoRosterView(logicalPath = logicalPath, context = context) }
        }
        "mosaico.channels_index", "mosaico.sessions_index" -> {
            { MosaicoIndexListView(logicalPath = logicalPath, resourceKind = resourceKind, context = context) }
        }
        else -> null
    }

    override fun makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: PluginHostContext,
        onSave: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit) = {
        MosaicoMountEditorView(
            binding = binding,
            suggestedMountPath = suggestedMountPath,
            onSave = onSave,
            onCancel = onCancel,
        )
    }

    override fun makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: PluginHostContext,
    ): (@Composable () -> Unit) = {
        MosaicoRosterBlockView(source = source, context = context)
    }

    override fun mentionEntities(query: String, context: PluginHostContext): List<MentionEntity> {
        refreshMentionsInBackground(context)
        val q = query.trim().lowercase()
        val entities = cachedMentions
        if (q.isEmpty()) return entities
        return entities.filter {
            it.handle.lowercase().contains(q) || it.displayName.lowercase().contains(q)
        }
    }

    override fun launcherCommands(context: PluginHostContext): List<PluginLauncherCommand> {
        val mounts = context.mountPoints(pluginId).filter { it.available }
        return buildList {
            mounts.firstOrNull()?.let { mount ->
                add(
                    PluginLauncherCommand(
                        id = "open-roster",
                        title = "Open Roster",
                        subtitle = mount.logicalPath,
                        icon = Icons.Default.Group,
                        perform = {
                            context.openPath("${mount.logicalPath.trimEnd('/')}/roster")
                            PluginCommandOutcome.Handled
                        },
                    ),
                )
            }
            add(
                PluginLauncherCommand(
                    id = "add-mount",
                    title = "Add Mount",
                    subtitle = "Mount a Mosaico workspace in this group",
                    icon = Icons.Default.Hub,
                    perform = {
                        context.presentSheet {
                            MosaicoMountEditorView(
                                binding = null,
                                suggestedMountPath = "/mosaico",
                                onSave = { binding ->
                                    runCatching { context.upsertMount(binding) }
                                    context.dismissSheet()
                                },
                                onCancel = { context.dismissSheet() },
                            )
                        }
                        PluginCommandOutcome.Handled
                    },
                ),
            )
        }
    }

    override fun onComputedMetadataLifecycleChanged(
        enabled: Boolean,
        context: PluginHostContext,
        sink: PluginMetadataSink,
    ) {
        metadataJob?.cancel()
        metadataJob = null
        if (!enabled) {
            sink.replaceMetadata(emptyMap())
            return
        }
        val bindings = context.noteBindings("mosaico-agent")
            .mapNotNull { (path, raw) ->
                val handle = normalizeAgentHandle(raw)
                if (handle.isEmpty()) null else path to handle
            }
        if (bindings.isEmpty()) {
            sink.replaceMetadata(emptyMap())
            return
        }
        val handles = bindings.map { it.second }.distinct().sorted()
        metadataJob = scope.launch {
            var sinceRevision = ""
            val initialParams = JsonObject(
                mapOf("handles" to JsonArray(handles.map { JsonPrimitive(it) })),
            ).toString()
            runCatching {
                val data = context.queryPlugin(pluginId, "session_properties", initialParams)
                MosaicoWireJson.decodeSessionProperties(data)
            }.getOrNull()?.let { snap ->
                sinceRevision = snap.revision
                sink.replaceMetadata(metadataFieldsByLogicalPath(bindings, snap))
            }
            while (isActive) {
                val waitParams = JsonObject(
                    mapOf(
                        "handles" to JsonArray(handles.map { JsonPrimitive(it) }),
                        "since_revision" to JsonPrimitive(sinceRevision),
                        "timeout_ms" to JsonPrimitive(20_000),
                    ),
                ).toString()
                val resp = runCatching {
                    val data = context.queryPlugin(pluginId, "wait_session_properties", waitParams)
                    MosaicoWireJson.decodeWaitSessionProperties(data)
                }.getOrNull()
                if (resp != null && resp.changed) {
                    sinceRevision = resp.snapshot.revision
                    sink.replaceMetadata(metadataFieldsByLogicalPath(bindings, resp.snapshot))
                } else {
                    delay(2_000)
                }
            }
        }
    }

    private fun refreshMentionsInBackground(context: PluginHostContext) {
        if (rosterJob?.isActive == true) return
        val mount = context.mountPoints(pluginId).firstOrNull { it.available } ?: return
        rosterJob = scope.launch {
            val rosterPath = "${mount.logicalPath.trimEnd('/')}/roster"
            val payload = runCatching { context.readVirtualResource(rosterPath) }.getOrNull() ?: return@launch
            val roster = MosaicoWireJson.decodeRoster(payload.bytes) ?: return@launch
            cachedMentions = roster.allEntries().mapNotNull { entry ->
                val handle = normalizeAgentHandle(entry.handle.ifBlank { entry.displayName })
                if (handle.isEmpty()) return@mapNotNull null
                val section = when (entry.kind.lowercase()) {
                    "permanent" -> MentionSection.PERMANENT
                    "person", "human" -> MentionSection.PEOPLE
                    else -> MentionSection.ACTIVE_EPHEMERAL
                }
                val tone = when (entry.state?.lowercase()) {
                    "working", "active" -> PluginStatusTone.ACTIVE
                    "error" -> PluginStatusTone.ERROR
                    else -> PluginStatusTone.NEUTRAL
                }
                MentionEntity(
                    pluginId = pluginId,
                    entityId = entry.id.ifBlank { handle },
                    handle = handle,
                    displayName = entry.displayName.ifBlank { "@$handle" },
                    section = section,
                    statusText = entry.status,
                    statusTone = tone,
                )
            }
        }
    }

    companion object {
        const val UNANSWERED_QUESTIONS_PROPERTY_KEY = "mosaico:unanswered-questions"

        fun normalizeAgentHandle(raw: String): String =
            raw.trim().trimStart('@').trim().lowercase()

        fun buildLocalConfigJson(localStore: SpitiLocalStore): String {
            val map = linkedMapOf<String, JsonPrimitive>()
            localStore.string(SpitiLocalStore.Keys.NOSTR_RELAY)?.let {
                map["relay_url"] = JsonPrimitive(it)
            }
            localStore.secret(SpitiLocalStore.Keys.NOSTR_NSEC)?.let {
                map["user_nsec"] = JsonPrimitive(it)
            }
            return JsonObject(map).toString()
        }

        fun metadataFieldsByLogicalPath(
            bindings: List<Pair<String, String>>,
            snapshot: MosaicoSessionPropertiesSnapshot,
        ): Map<String, List<PluginNoteMetadataField>> {
            val result = LinkedHashMap<String, List<PluginNoteMetadataField>>()
            for ((logicalPath, rawHandle) in bindings) {
                val handle = normalizeAgentHandle(rawHandle)
                val state = snapshot.sessions[handle] ?: continue
                if (!state.complete || state.unansweredQuestions == null) continue
                result[logicalPath] = listOf(
                    PluginNoteMetadataField(
                        key = UNANSWERED_QUESTIONS_PROPERTY_KEY,
                        label = "Unanswered Questions",
                        value = if (state.unansweredQuestions) "true" else "false",
                    ),
                )
            }
            return result
        }
    }
}

@Composable
private fun MosaicoSettingsView(
    plugin: MosaicoUIPlugin,
    context: PluginHostContext,
) {
    var enabledInGroup by remember { mutableStateOf(context.isPluginEnabled(plugin.pluginId)) }
    var mounts by remember { mutableStateOf(context.mountBindings(plugin.pluginId)) }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    val relayUrl = context.localStore.string(SpitiLocalStore.Keys.NOSTR_RELAY)
    val hasKey = context.localStore.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC)

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Card(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text("Enable Mosaico in this Group", style = MaterialTheme.typography.titleMedium)
                    Text(
                        text = if (enabledInGroup) "Enabled for this group" else "Off by default in each group",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(
                    checked = enabledInGroup,
                    onCheckedChange = { next ->
                        try {
                            context.setPluginEnabled(plugin.pluginId, next)
                            enabledInGroup = context.isPluginEnabled(plugin.pluginId)
                            mounts = context.mountBindings(plugin.pluginId)
                            errorMessage = null
                        } catch (e: Throwable) {
                            errorMessage = e.message ?: "Failed to toggle Mosaico"
                            enabledInGroup = context.isPluginEnabled(plugin.pluginId)
                        }
                    },
                    modifier = Modifier.testTag("mosaico-settings-enable-toggle"),
                )
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Device Nostr Connection", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Text(
                    text = "Relay: ${relayUrl ?: "Not configured (set in Settings → Nostr)"}",
                    style = MaterialTheme.typography.bodySmall,
                )
                Text(
                    text = "Signing key: ${if (hasKey) "Configured on this device" else "Not configured"}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Mounts", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            OutlinedButton(
                onClick = {
                    context.presentSheet {
                        MosaicoMountEditorView(
                            binding = null,
                            suggestedMountPath = "/mosaico",
                            onSave = { binding ->
                                runCatching { context.upsertMount(binding) }
                                mounts = context.mountBindings(plugin.pluginId)
                                context.dismissSheet()
                            },
                            onCancel = { context.dismissSheet() },
                        )
                    }
                },
            ) {
                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("Add Mount", modifier = Modifier.padding(start = 6.dp))
            }
        }

        if (mounts.isEmpty()) {
            Text(
                text = "No Mosaico mounts configured in this group yet.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        } else {
            for (mount in mounts) {
                Card(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(mount.mountPath ?: mount.pattern ?: mount.id, style = MaterialTheme.typography.titleSmall)
                            Text(
                                text = mount.optionsJson,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        IconButton(
                            onClick = {
                                runCatching { context.removeMount(mount.id) }
                                mounts = context.mountBindings(plugin.pluginId)
                            },
                        ) {
                            Icon(Icons.Default.Delete, contentDescription = "Remove mount")
                        }
                    }
                }
            }
        }

        errorMessage?.let { err ->
            Text(err, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
        }
    }
}

@Composable
private fun MosaicoMountEditorView(
    binding: PluginMountBinding?,
    suggestedMountPath: String?,
    onSave: (PluginMountBinding) -> Unit,
    onCancel: () -> Unit,
) {
    var mountPath by remember { mutableStateOf(binding?.mountPath ?: suggestedMountPath ?: "/mosaico") }
    var workspaceFilter by remember { mutableStateOf("") }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    Column(
        modifier = Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = if (binding == null) "Add Mosaico Mount" else "Edit Mosaico Mount",
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold,
        )
        OutlinedTextField(
            value = mountPath,
            onValueChange = {
                mountPath = it
                errorMessage = null
            },
            label = { Text("Mount path (e.g. /mosaico)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        OutlinedTextField(
            value = workspaceFilter,
            onValueChange = { workspaceFilter = it },
            label = { Text("Workspace filter (optional)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        errorMessage?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
        ) {
            TextButton(onClick = onCancel) { Text("Cancel") }
            Button(
                colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                onClick = {
                    val trimmedPath = mountPath.trim()
                    if (!trimmedPath.startsWith("/") || trimmedPath.length < 2) {
                        errorMessage = "Mount path must start with '/'"
                        return@Button
                    }
                    val opts = if (workspaceFilter.trim().isNotEmpty()) {
                        JsonObject(mapOf("workspace" to JsonPrimitive(workspaceFilter.trim()))).toString()
                    } else {
                        binding?.optionsJson ?: "{}"
                    }
                    onSave(
                        PluginMountBinding(
                            id = binding?.id ?: "mosaico-${UUID.randomUUID().toString().take(8)}",
                            pluginId = "mosaico",
                            mountPath = trimmedPath,
                            pattern = binding?.pattern,
                            optionsJson = opts,
                        ),
                    )
                },
            ) {
                Text("Save Mount")
            }
        }
        Spacer(modifier = Modifier.height(12.dp))
    }
}

@Composable
private fun MosaicoChannelView(
    logicalPath: String,
    context: PluginHostContext,
) {
    val scope = rememberCoroutineScope()
    var payload by remember(logicalPath) { mutableStateOf<MosaicoChannelPayload?>(null) }
    var cursor by remember(logicalPath) { mutableStateOf<String?>(null) }
    var errorMessage by remember(logicalPath) { mutableStateOf<String?>(null) }
    var composerText by remember(logicalPath) { mutableStateOf("") }
    var isSending by remember(logicalPath) { mutableStateOf(false) }

    LaunchedEffect(logicalPath) {
        errorMessage = null
        try {
            val raw = context.readVirtualResource(logicalPath)
            val decoded = MosaicoWireJson.decodeChannel(raw.bytes)
            payload = decoded
            cursor = decoded?.cursor ?: raw.cursor
        } catch (e: Throwable) {
            errorMessage = e.message ?: "Failed to load channel"
        }
        while (isActive) {
            val delta = runCatching {
                context.pollVirtualDelta(logicalPath, cursor, 15_000)
            }.getOrNull()
            if (delta != null) {
                cursor = delta.cursor
                delta.payload?.let { updated ->
                    MosaicoWireJson.decodeChannel(updated.bytes)?.let { payload = it }
                }
            } else {
                delay(2_000)
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize().testTag("mosaico-channel-view")) {
        val channel = payload
        when {
            errorMessage != null -> {
                Box(modifier = Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    Text(errorMessage.orEmpty(), color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp))
                }
            }
            channel == null -> {
                Box(modifier = Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }
            }
            else -> {
                LazyColumn(
                    modifier = Modifier.weight(1f).fillMaxWidth().padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    item(key = "header") {
                        Text(
                            text = channel.channel.ifBlank { logicalPath },
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(top = 12.dp, bottom = 4.dp),
                        )
                    }
                    if (channel.messages.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                text = "No messages yet.",
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 24.dp),
                            )
                        }
                    } else {
                        items(channel.messages, key = { it.id }) { msg ->
                            MosaicoMessageCard(
                                message = msg,
                                onSubmitAnswers = { answersJson ->
                                    scope.launch {
                                        val res = runCatching {
                                            context.invokeVirtualAction(logicalPath, "answer_questions", answersJson)
                                        }.getOrNull()
                                        res?.updatedPayload?.let { updated ->
                                            MosaicoWireJson.decodeChannel(updated.bytes)?.let { payload = it }
                                        }
                                    }
                                },
                            )
                        }
                    }
                }
            }
        }

        HorizontalDivider()
        Row(
            modifier = Modifier.fillMaxWidth().padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = composerText,
                onValueChange = { composerText = it },
                placeholder = { Text("Message channel…") },
                modifier = Modifier.weight(1f).testTag("mosaico-reply-input"),
                maxLines = 4,
            )
            IconButton(
                enabled = !isSending && composerText.trim().isNotEmpty(),
                onClick = {
                    val body = composerText.trim()
                    isSending = true
                    scope.launch {
                        val actionJson = JsonObject(mapOf("body" to JsonPrimitive(body))).toString()
                        val res = runCatching {
                            context.invokeVirtualAction(logicalPath, "post_message", actionJson)
                        }.getOrNull()
                        isSending = false
                        if (res?.ok == true) {
                            composerText = ""
                            res.updatedPayload?.let { updated ->
                                MosaicoWireJson.decodeChannel(updated.bytes)?.let { payload = it }
                            }
                        }
                    }
                },
                modifier = Modifier.testTag("mosaico-reply-send"),
            ) {
                Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send message")
            }
        }
    }
}

@Composable
private fun MosaicoMessageCard(
    message: MosaicoMessage,
    onSubmitAnswers: (String) -> Unit,
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = message.from.ifBlank { "Participant" },
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                if (message.recipients.isNotEmpty()) {
                    Text(
                        text = "→ ${message.recipients.joinToString(", ")}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (message.body.isNotBlank()) {
                SelectionContainer {
                    Text(text = message.body, style = MaterialTheme.typography.bodyMedium)
                }
            }
            if (message.questions.isNotEmpty()) {
                MosaicoQuestionCard(
                    messageId = message.id,
                    questions = message.questions,
                    existingAnswer = message.answer,
                    onSubmitAnswers = onSubmitAnswers,
                )
            }
        }
    }
}

@Composable
private fun MosaicoQuestionCard(
    messageId: String,
    questions: List<MosaicoQuestion>,
    existingAnswer: MosaicoAnswerSummary?,
    onSubmitAnswers: (String) -> Unit,
) {
    val selections = remember(messageId) { mutableStateMapOf<String, List<String>>() }
    Surface(
        tonalElevation = 1.dp,
        shape = MaterialTheme.shapes.medium,
        modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (existingAnswer != null) {
                Text(
                    text = "Answered by ${existingAnswer.author}",
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                for (a in existingAnswer.answers) {
                    Text(
                        text = "• ${a.questionId}: ${a.values.joinToString(", ")}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            } else {
                for (q in questions) {
                    Text(q.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    q.description?.takeIf { it.isNotBlank() }?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    when (q.kind) {
                        MosaicoQuestionKind.SINGLE_CHOICE -> {
                            val chosen = selections[q.id]?.firstOrNull()
                            for (opt in q.options) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { selections[q.id] = listOf(opt.id) },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    RadioButton(
                                        selected = chosen == opt.id,
                                        onClick = { selections[q.id] = listOf(opt.id) },
                                    )
                                    Text(opt.title, style = MaterialTheme.typography.bodyMedium)
                                }
                            }
                        }
                        MosaicoQuestionKind.MULTIPLE_CHOICE -> {
                            val chosen = selections[q.id].orEmpty().toSet()
                            for (opt in q.options) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            val next = if (opt.id in chosen) chosen - opt.id else chosen + opt.id
                                            selections[q.id] = next.toList()
                                        },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Checkbox(
                                        checked = opt.id in chosen,
                                        onCheckedChange = {
                                            val next = if (opt.id in chosen) chosen - opt.id else chosen + opt.id
                                            selections[q.id] = next.toList()
                                        },
                                    )
                                    Text(opt.title, style = MaterialTheme.typography.bodyMedium)
                                }
                            }
                        }
                        MosaicoQuestionKind.FREEFORM -> {
                            val textVal = selections[q.id]?.firstOrNull().orEmpty()
                            OutlinedTextField(
                                value = textVal,
                                onValueChange = { selections[q.id] = listOf(it) },
                                placeholder = { Text("Your answer…") },
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
                Button(
                    colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                    onClick = {
                        val answersArray = JsonArray(
                            questions.map { q ->
                                JsonObject(
                                    mapOf(
                                        "question_id" to JsonPrimitive(q.id),
                                        "values" to JsonArray(selections[q.id].orEmpty().map { JsonPrimitive(it) }),
                                    ),
                                )
                            },
                        )
                        val body = JsonObject(
                            mapOf(
                                "event_id" to JsonPrimitive(messageId),
                                "answers" to answersArray,
                            ),
                        ).toString()
                        onSubmitAnswers(body)
                    },
                ) {
                    Text("Submit Answers")
                }
            }
        }
    }
}

@Composable
private fun MosaicoSessionView(
    logicalPath: String,
    context: PluginHostContext,
) {
    var session by remember(logicalPath) { mutableStateOf<MosaicoSessionPayload?>(null) }
    var errorMessage by remember(logicalPath) { mutableStateOf<String?>(null) }

    LaunchedEffect(logicalPath) {
        try {
            val raw = context.readVirtualResource(logicalPath)
            session = MosaicoWireJson.decodeSession(raw.bytes)
        } catch (e: Throwable) {
            errorMessage = e.message ?: "Failed to load session"
        }
    }

    Column(modifier = Modifier.fillMaxSize().padding(16.dp).testTag("mosaico-session-view")) {
        val loaded = session
        when {
            errorMessage != null -> Text(errorMessage.orEmpty(), color = MaterialTheme.colorScheme.error)
            loaded == null -> Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            else -> {
                Text(
                    text = loaded.name.ifBlank { loaded.handle.ifBlank { logicalPath } },
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = listOfNotNull(loaded.state.takeIf { it.isNotBlank() }, loaded.branch, loaded.host).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                loaded.status?.takeIf { it.isNotBlank() }?.let {
                    Text(it, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 6.dp))
                }
                Spacer(modifier = Modifier.height(12.dp))
                LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(loaded.messages, key = { it.id }) { msg ->
                        MosaicoMessageCard(message = msg, onSubmitAnswers = {})
                    }
                }
            }
        }
    }
}

@Composable
private fun MosaicoRosterView(
    logicalPath: String,
    context: PluginHostContext,
) {
    var roster by remember(logicalPath) { mutableStateOf<MosaicoRosterPayload?>(null) }
    var errorMessage by remember(logicalPath) { mutableStateOf<String?>(null) }

    LaunchedEffect(logicalPath) {
        try {
            val raw = context.readVirtualResource(logicalPath)
            roster = MosaicoWireJson.decodeRoster(raw.bytes)
        } catch (e: Throwable) {
            errorMessage = e.message ?: "Failed to load roster"
        }
    }

    Box(modifier = Modifier.fillMaxSize().testTag("mosaico-roster-view")) {
        when {
            errorMessage != null -> Text(errorMessage.orEmpty(), color = MaterialTheme.colorScheme.error, modifier = Modifier.align(Alignment.Center).padding(16.dp))
            roster == null -> CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            else -> {
                val entries = roster!!.allEntries()
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    items(entries, key = { it.id.ifBlank { it.handle } }) { member ->
                        ListItem(
                            headlineContent = { Text(member.displayName.ifBlank { "@${member.handle}" }) },
                            supportingContent = member.status?.takeIf { it.isNotBlank() }?.let { { Text(it) } },
                            trailingContent = member.state?.takeIf { it.isNotBlank() }?.let { { Text(it, style = MaterialTheme.typography.labelSmall) } },
                        )
                        HorizontalDivider()
                    }
                }
            }
        }
    }
}

@Composable
private fun MosaicoIndexListView(
    logicalPath: String,
    resourceKind: String,
    context: PluginHostContext,
) {
    var nodes by remember(logicalPath) { mutableStateOf<List<PluginVirtualNode>?>(null) }
    var reloadNonce by remember(logicalPath) { mutableStateOf(0) }

    LaunchedEffect(logicalPath, reloadNonce) {
        nodes = runCatching { context.listVirtualChildren(logicalPath, null, 100).nodes }
            .getOrDefault(emptyList())
    }

    Column(modifier = Modifier.fillMaxSize().testTag("mosaico-index-view")) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = if (resourceKind == "mosaico.channels_index") "Channels" else "Sessions",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            IconButton(onClick = { reloadNonce += 1 }) {
                Icon(Icons.Default.Refresh, contentDescription = "Refresh")
            }
        }
        HorizontalDivider()
        val loaded = nodes
        if (loaded == null) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        } else if (loaded.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("Nothing here yet.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        } else {
            LazyColumn(modifier = Modifier.fillMaxSize()) {
                items(loaded, key = { it.logicalPath }) { node ->
                    ListItem(
                        headlineContent = { Text(node.title) },
                        supportingContent = node.badgeText?.let { { Text(it) } },
                        leadingContent = { Icon(Icons.Default.Forum, contentDescription = null) },
                        modifier = Modifier.clickable { context.openPath(node.logicalPath) },
                    )
                    HorizontalDivider()
                }
            }
        }
    }
}

@Composable
private fun MosaicoRosterBlockView(
    source: String,
    context: PluginHostContext,
) {
    Card(
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("Mosaico Block", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
            Text(
                text = source.trim().ifBlank { "Mounted Mosaico view" },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
