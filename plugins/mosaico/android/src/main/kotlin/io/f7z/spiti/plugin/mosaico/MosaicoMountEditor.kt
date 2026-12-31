package io.f7z.spiti.plugin.mosaico

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import io.f7z.spiti.extensionpoints.SpitiServices
import io.f7z.spiti.extensionpoints.PluginMountBinding
import io.f7z.spiti.extensionpoints.SpitiPluginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

@Composable
internal fun MosaicoMountEditorView(
    binding: PluginMountBinding?,
    suggestedMountPath: String?,
    context: SpitiServices,
    client: MosaicoBackendClient?,
    onSaved: (PluginMountBinding) -> Unit,
    onCancel: () -> Unit,
) {
    val options = remember(binding) {
        runCatching { MosaicoMountOptions.decode(binding?.optionsJson ?: "{}") }.getOrNull()
    }
    var draft by remember(binding) { mutableStateOf(options?.draft() ?: MosaicoMountDraft()) }
    var mountPath by remember(binding, suggestedMountPath) {
        mutableStateOf(binding?.mountPath ?: binding?.pattern ?: suggestedMountPath ?: "/mosaico")
    }
    var catalog by remember(binding) { mutableStateOf(MosaicoCatalog()) }
    val editingGroupId = remember(context, binding) { context.activeGroupId }
    var saving by remember(binding) { mutableStateOf(false) }
    var filters by remember(binding) { mutableStateOf<MosaicoMountFilterState?>(null) }
    var filtering by remember(binding) { mutableStateOf(false) }
    var filterError by remember(binding) { mutableStateOf<String?>(null) }
    val filterMutex = remember(context, binding) { Mutex() }
    val scope = rememberCoroutineScope()
    var catalogFailed by remember(binding) { mutableStateOf(false) }
    var loading by remember(binding) { mutableStateOf(true) }
    var retry by remember(binding) { mutableStateOf(0) }
    var picker by remember(binding) { mutableStateOf<MosaicoMountFilter?>(null) }
    var showViewChoices by remember(binding) { mutableStateOf(false) }
    var error by remember(binding) { mutableStateOf<String?>(null) }

    suspend fun refreshFilters(edit: MosaicoMountFilterEdit? = null) {
        val saved = options ?: return
        filterMutex.withLock {
            filtering = true
            filterError = null
            try {
                val input = filters?.filterInput() ?: saved.filterInput
                val activeClient = checkNotNull(client) { "Mosaico backend is unavailable." }
                val next = loadMosaicoMountFilters(activeClient, input, catalog, edit)
                draft = draft.copy(selections = next.selections)
                filters = next
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                filterError = failure.message ?: "Couldn't prepare mount filters."
            } finally {
                filtering = false
            }
        }
    }

    LaunchedEffect(context, options, retry) {
        if (filters == null) refreshFilters()
        loading = true
        catalogFailed = false
        try {
            val activeClient = checkNotNull(client) { "Mosaico backend is unavailable." }
            catalog = loadMosaicoCatalog(activeClient, options?.relay)
            refreshFilters()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            catalogFailed = true
        } finally {
            loading = false
        }
    }

    Column(
        modifier = Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = if (binding == null) "Add Mosaico Mount" else "Edit Mosaico Mount",
            style = MaterialTheme.typography.titleLarge,
        )
        if (binding == null) {
            OutlinedTextField(
                value = mountPath,
                onValueChange = {
                    mountPath = it
                    error = null
                },
                label = { Text("Mount path") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().testTag("mosaico-mount-path"),
            )
        } else {
            ListItem(
                headlineContent = { Text(if (binding.pattern == null) "Mount path" else "Path pattern") },
                supportingContent = { Text(mountPath) },
            )
        }

        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("Show", modifier = Modifier.weight(1f))
            Column {
                OutlinedButton(onClick = { showViewChoices = true }) { Text(draft.view.title) }
                DropdownMenu(expanded = showViewChoices, onDismissRequest = { showViewChoices = false }) {
                    MosaicoMountView.entries.forEach { view ->
                        DropdownMenuItem(
                            text = { Text(view.title) },
                            onClick = {
                                draft = draft.copy(view = view)
                                showViewChoices = false
                            },
                        )
                    }
                }
            }
        }
        if (draft.view != MosaicoMountView.CHANNELS) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Include stopped sessions", modifier = Modifier.weight(1f))
                Switch(
                    checked = draft.includeStopped,
                    onCheckedChange = { draft = draft.copy(includeStopped = it) },
                )
            }
        }
        if (loading || filtering) LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        if (catalogFailed) {
            Text("Couldn't load relay choices. You can still remove saved filters.", style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = { retry++ }) { Text("Retry") }
        }
        filterError?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
            TextButton(onClick = { scope.launch { refreshFilters() } }) { Text("Retry filters") }
        }
        MosaicoMountFilter.entries.forEach { filter ->
            val selected = draft[filter]
            ListItem(
                headlineContent = { Text(filter.title) },
                supportingContent = { Text(selectionSummary(selected, filter.emptyLabel)) },
                trailingContent = {
                    TextButton(
                        onClick = { picker = filter },
                        enabled = filters != null && !filtering,
                        modifier = Modifier.testTag("mosaico-filter-${filter.key}"),
                    ) { Text("Choose") }
                },
            )
        }

        val saveError = error ?: if (options == null) "The mount's saved options couldn't be read." else null
        if (saveError != null) {
            Text(saveError, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
        }
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onCancel) { Text("Cancel") }
            Button(
                colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                enabled = options != null && filters != null && !filtering && !saving,
                modifier = Modifier.testTag("mosaico-mount-save"),
                onClick = {
                    saving = true
                    scope.launch {
                        try {
                            val activeClient = checkNotNull(client) { "Mosaico backend is unavailable." }
                            val saved = saveMosaicoMount(activeClient, binding, mountPath, draft, editingGroupId)
                            onSaved(saved)
                            error = null
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: Exception) {
                            error = failure.message ?: "Couldn't save the mount."
                        } finally {
                            saving = false
                        }
                    }
                },
            ) {
                Text(if (binding == null) "Add mount" else "Save")
            }
        }
    }

    picker?.let { filter ->
        MosaicoCatalogPicker(
            filter = filter,
            rows = filters?.rows?.get(filter.key).orEmpty(),
            filtering = filtering,
            filterError = filterError,
            onToggle = { value ->
                error = null
                scope.launch { refreshFilters(MosaicoMountFilterEdit(filter.key, value)) }
            },
            onDismiss = { picker = null },
        )
    }
}

@Composable
private fun MosaicoCatalogPicker(
    filter: MosaicoMountFilter,
    rows: List<MosaicoMountFilterRow>,
    filtering: Boolean,
    filterError: String?,
    onToggle: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    var query by remember(filter) { mutableStateOf("") }
    val token = query.trim()
    val choices = rows.filter {
        it.value.contains(token, ignoreCase = true) || it.description.contains(token, ignoreCase = true)
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(filter.title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    label = { Text("Search choices") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                filterError?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                }
                if (choices.isEmpty()) {
                    Text(if (token.isEmpty()) "No choices available." else "No matching choices.")
                } else {
                    LazyColumn(modifier = Modifier.heightIn(max = 300.dp)) {
                        items(choices, key = { it.id }) { choice ->
                            val description = if (choice.available) choice.description else "Saved filter"
                            ListItem(
                                headlineContent = { Text(choice.value) },
                                supportingContent = description.takeIf(String::isNotBlank)?.let { subtitle ->
                                    { Text(subtitle) }
                                },
                                trailingContent = { Checkbox(choice.selected, onCheckedChange = null) },
                                modifier = Modifier.toggleable(
                                    value = choice.selected,
                                    enabled = !filtering,
                                    role = Role.Checkbox,
                                    onValueChange = { onToggle(choice.value) },
                                ),
                            )
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
    )
}

private fun selectionSummary(selected: List<String>, emptyLabel: String): String =
    when (selected.size) {
        0 -> emptyLabel
        1, 2 -> selected.joinToString()
        else -> "${selected.size} selected"
    }
