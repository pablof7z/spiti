package io.f7z.spiti.plugin.mosaico

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.Hub
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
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
import io.f7z.spiti.pluginkit.PluginLauncherPrompt
import io.f7z.spiti.pluginkit.PluginMentionProviding
import io.f7z.spiti.pluginkit.PluginMetadataSink
import io.f7z.spiti.pluginkit.PluginMountBinding
import io.f7z.spiti.pluginkit.PluginMountEditorProviding
import io.f7z.spiti.pluginkit.PluginNoteMetadataField
import io.f7z.spiti.pluginkit.PluginResourceProviding
import io.f7z.spiti.pluginkit.PluginStatusTone
import io.f7z.spiti.pluginkit.PluginVirtualNode
import io.f7z.spiti.pluginkit.SpitiLocalStore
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

/**
 * Compiled Android UI plugin for Mosaico (`plugins/mosaico/android`).
 * Implements 6 opt-in capabilities: Resource views (channels, sessions, roster, indexes),
 * Mount editor, Fenced `mosaico` block, `@`-mentions, Launcher commands, and
 * `mosaico:unanswered-questions` computed metadata.
 */
class MosaicoUIPlugin(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
) : SpitiUIPlugin,
    PluginResourceProviding,
    PluginMountEditorProviding,
    PluginFencedBlockProviding,
    PluginMentionProviding,
    PluginLauncherCommandProviding,
    PluginComputedPropertyProviding {

    override val pluginId: String = MOSAICO_PLUGIN_ID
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
        onSaved: (PluginMountBinding) -> Unit,
        onCancel: () -> Unit,
    ): (@Composable () -> Unit) = {
        MosaicoMountEditorView(
            binding = binding,
            suggestedMountPath = suggestedMountPath,
            context = context,
            onSaved = onSaved,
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
                    id = "mount-view",
                    title = "Mount Mosaico View",
                    subtitle = "Attach a live Mosaico view at a new path",
                    icon = Icons.Default.Hub,
                    acceptsPathInput = true,
                    perform = { input ->
                        val scopePath = context.selectedLogicalPath?.let(::normalizeMosaicoMountPath)
                        val raw = input?.trim().orEmpty()
                        val target = raw.takeIf { it.isNotEmpty() }?.let {
                            val candidate = if (it.startsWith('/') || scopePath == null) it else "$scopePath/$it"
                            normalizeMosaicoMountPath(candidate)?.takeUnless(context::pathExists)
                        }
                        if (target == null) {
                            PluginCommandOutcome.PromptLauncher(PluginLauncherPrompt(
                                scopePath = scopePath,
                                query = raw.ifEmpty { "mosaico" },
                                verb = "Mount Mosaico View",
                            ))
                        } else {
                            context.presentSheet {
                                MosaicoMountEditorView(
                                    binding = null,
                                    suggestedMountPath = target,
                                    context = context,
                                    onSaved = {
                                        context.dismissSheet()
                                        it.mountPath?.let(context::openPath)
                                    },
                                    onCancel = context::dismissSheet,
                                )
                            }
                            PluginCommandOutcome.Handled
                        }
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
                val section = if (entry.isPermanent) MentionSection.PERMANENT else MentionSection.ACTIVE_EPHEMERAL
                val tone = when (entry.state.lowercase()) {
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
                    statusText = entry.status.takeIf(String::isNotBlank),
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
                map["relay"] = JsonPrimitive(it)
            }
            localStore.secret(SpitiLocalStore.Keys.NOSTR_NSEC)?.let {
                map["nsec"] = JsonPrimitive(it)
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

private data class MosaicoMountEdit(val original: PluginMountBinding?)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MosaicoSettingsView(
    plugin: MosaicoUIPlugin,
    context: PluginHostContext,
) {
    var enabledInGroup by remember { mutableStateOf(context.isPluginEnabled(plugin.pluginId)) }
    var mounts by remember { mutableStateOf(context.mountBindings(plugin.pluginId)) }
    var mountEdit by remember { mutableStateOf<MosaicoMountEdit?>(null) }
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
                onClick = { mountEdit = MosaicoMountEdit(original = null) },
                modifier = Modifier.testTag("mosaico-settings-add-mount"),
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
                        }
                        TextButton(
                            onClick = {
                                val current = context.mountBindings(plugin.pluginId)
                                mounts = current
                                mountEdit = current.firstOrNull { it.id == mount.id }?.let(::MosaicoMountEdit)
                            },
                            modifier = Modifier.testTag("mosaico-settings-edit-mount"),
                        ) {
                            Text("Edit")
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

    mountEdit?.let { editing ->
        ModalBottomSheet(onDismissRequest = { mountEdit = null }) {
            MosaicoMountEditorView(
                binding = editing.original,
                suggestedMountPath = null,
                context = context,
                onSaved = {
                    mounts = context.mountBindings(plugin.pluginId)
                    mountEdit = null
                },
                onCancel = { mountEdit = null },
            )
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
                    items(entries, key = { "${it.isPermanent}:${it.id}" }) { member ->
                        ListItem(
                            headlineContent = { Text(member.displayName.ifBlank { "@${member.handle}" }) },
                            supportingContent = member.status.takeIf { it.isNotBlank() }?.let { { Text(it) } },
                            trailingContent = member.state.takeIf { it.isNotBlank() }?.let { { Text(it, style = MaterialTheme.typography.labelSmall) } },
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
