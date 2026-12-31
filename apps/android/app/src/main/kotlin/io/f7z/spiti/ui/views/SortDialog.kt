package io.f7z.spiti.ui.views

import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.SortClause
import io.f7z.spiti.domain.views.SortDirection
import io.f7z.spiti.domain.views.SortKey
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.extensionpoints.PluginComputedPropertyDescriptor
import uniffi.notes_peer.FfiPluginPropertyDescriptor

internal fun buildSortFields(
    propertyKeys: Collection<String>,
    computed: List<PluginComputedPropertyDescriptor>,
    persistedPluginProperties: List<FfiPluginPropertyDescriptor> = emptyList(),
): Map<SortKey, String> = buildMap {
    (SortSpec.STANDARD_KEYS + SortKey.LastPresence).forEach { put(it, it.label) }
    propertyKeys.forEach { label ->
        val key = SortKey.canonicalPropertyKey(label)
        if (key.isNotBlank()) put(SortKey.Property(key), label)
    }
    persistedPluginProperties.filter { !it.liveOnly }.sortedBy { it.label.ifBlank { it.key } }.forEach { property ->
        val key = SortKey.canonicalPropertyKey(property.key)
        if (key.isNotBlank()) put(SortKey.Property(key), property.label.ifBlank { property.key })
    }
    computed.sortedBy { it.label }.forEach { property ->
        put(SortKey.Property(SortKey.canonicalPropertyKey(property.key)), property.label)
    }
}

@Composable
internal fun SortDialog(
    sort: SortSpec,
    fields: Map<SortKey, String>,
    onApply: (SortSpec) -> Unit,
    onDismiss: () -> Unit,
    title: String = "Custom Sort",
) {
    var clauses by remember(sort) { mutableStateOf(sort.clauses) }
    val unused = fields.filterKeys { key -> clauses.none { it.key == key } }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(
                modifier = Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                clauses.forEachIndexed { index, clause ->
                    val keyLabel = fields[clause.key] ?: "Unavailable property"
                    Column(Modifier.fillMaxWidth()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.weight(1f)) {
                                SortKeyMenu(
                                    label = "${index + 1}. $keyLabel",
                                    fields = mapOf(clause.key to keyLabel) + unused,
                                    selected = clause.key,
                                    onSelect = { key ->
                                        clauses = clauses.toMutableList().apply { set(index, clause.copy(key = key)) }
                                    },
                                )
                            }
                            if (index > 0) {
                                IconButton(onClick = {
                                    clauses = clauses.toMutableList().apply { add(index - 1, removeAt(index)) }
                                }) {
                                    Icon(Icons.Default.ArrowUpward, "Move $keyLabel up")
                                }
                            }
                            if (clauses.size > 1) {
                                IconButton(onClick = {
                                    clauses = clauses.filterIndexed { position, _ -> position != index }
                                }) {
                                    Icon(Icons.Default.Close, "Remove $keyLabel")
                                }
                            }
                        }
                        val descending = clause.direction == SortDirection.DESCENDING
                        Row(
                            modifier = Modifier.fillMaxWidth().sizeIn(minHeight = 48.dp)
                                .toggleable(value = descending, role = Role.Checkbox) { checked ->
                                    val direction = if (checked) SortDirection.DESCENDING else SortDirection.ASCENDING
                                    clauses = clauses.toMutableList().apply { set(index, clause.copy(direction = direction)) }
                                },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Checkbox(checked = descending, onCheckedChange = null)
                            Text("Descending", modifier = Modifier.padding(start = 8.dp))
                        }
                    }
                }
                if (unused.isNotEmpty()) {
                    SortKeyMenu(label = "Add sort field", fields = unused, onSelect = { key ->
                        clauses = clauses + SortClause(key, key.defaultDirection)
                    })
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { onApply(sort.copy(clauses = clauses)) },
                modifier = Modifier.testTag("custom-sort-apply"),
            ) { Text("Apply") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun SortKeyMenu(
    label: String,
    fields: Map<SortKey, String>,
    onSelect: (SortKey) -> Unit,
    selected: SortKey? = null,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        TextButton(onClick = { expanded = true }) { Text(label) }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            fields.forEach { (key, fieldLabel) ->
                DropdownMenuItem(
                    text = { Text(fieldLabel) },
                    leadingIcon = if (key == selected) {
                        { Checkbox(checked = true, onCheckedChange = null) }
                    } else null,
                    onClick = {
                        expanded = false
                        onSelect(key)
                    },
                )
            }
        }
    }
}
