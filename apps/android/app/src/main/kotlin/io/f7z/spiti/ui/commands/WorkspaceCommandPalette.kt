package io.f7z.spiti.ui.commands

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import io.f7z.spiti.domain.views.CommandPalette
import io.f7z.spiti.domain.views.CommandSearchItem

data class WorkspaceCommand(val item: CommandSearchItem, val perform: () -> Unit)

@Composable
fun WorkspaceCommandPalette(
    commands: List<WorkspaceCommand>,
    groupId: String,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val history = remember(context, groupId) { CommandHistory(context, groupId) }
    val recent = remember(history) { history.read() }
    var query by remember { mutableStateOf("") }
    var selectedId by remember { mutableStateOf<String?>(null) }
    val matches = CommandPalette.filter(commands.map { it.item }, query, recent)
    val selection = selectedId?.takeIf { id -> matches.any { it.item.id == id } } ?: matches.firstOrNull()?.item?.id
    val focus = remember { FocusRequester() }
    val list = rememberLazyListState()

    fun run(id: String?) {
        val command = commands.firstOrNull { it.item.id == id } ?: return
        history.record(command.item.id)
        onDismiss()
        command.perform()
    }

    LaunchedEffect(selection) {
        val index = matches.indexOfFirst { it.item.id == selection }
        if (index >= 0 && list.layoutInfo.visibleItemsInfo.none { it.index == index }) {
            list.scrollToItem(index)
        }
    }

    Dialog(onDismissRequest = onDismiss) {
        Surface(shape = MaterialTheme.shapes.extraLarge) {
            Column(modifier = Modifier.padding(vertical = 12.dp).testTag("command-palette")) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it; selectedId = null },
                    label = { Text("Command Palette") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { run(selection) }),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp)
                        .focusRequester(focus)
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            when (event.key) {
                                Key.DirectionDown -> { selectedId = CommandPalette.move(selection, 1, matches); true }
                                Key.DirectionUp -> { selectedId = CommandPalette.move(selection, -1, matches); true }
                                Key.Enter, Key.NumPadEnter -> { run(selection); true }
                                Key.Escape -> { onDismiss(); true }
                                else -> false
                            }
                        }
                        .testTag("command-palette-search"),
                )
                LaunchedEffect(Unit) { focus.requestFocus() }
                if (matches.isEmpty()) {
                    Text("No matching commands", modifier = Modifier.padding(16.dp))
                } else {
                    LazyColumn(
                        state = list,
                        contentPadding = PaddingValues(top = 8.dp),
                        modifier = Modifier.heightIn(max = 360.dp),
                    ) {
                        items(matches, key = { it.item.id }) { match ->
                            val item = match.item
                            val isSelected = item.id == selection
                            ListItem(
                                headlineContent = {
                                    Text(buildAnnotatedString {
                                        append(item.title)
                                        for (index in match.titleIndices) {
                                            if (index in item.title.indices) {
                                                addStyle(SpanStyle(fontWeight = FontWeight.Bold), index, index + 1)
                                            }
                                        }
                                    })
                                },
                                supportingContent = { Text(listOfNotNull(item.category, item.subtitle).joinToString(" · ")) },
                                colors = ListItemDefaults.colors(
                                    containerColor = if (isSelected) MaterialTheme.colorScheme.secondaryContainer
                                    else MaterialTheme.colorScheme.surface,
                                ),
                                modifier = Modifier.semantics { selected = isSelected }
                                    .clickable { run(item.id) }.testTag("command-${item.id}"),
                            )
                        }
                    }
                }
            }
        }
    }
}

private class CommandHistory(context: Context, private val groupId: String) {
    private val preferences = context.getSharedPreferences("command-history", Context.MODE_PRIVATE)

    fun read(): List<String> = preferences.getString(groupId, null).orEmpty().lineSequence()
        .filter(String::isNotBlank).take(12).toList()

    fun record(id: String) {
        preferences.edit().putString(groupId, (listOf(id) + read().filterNot { it == id }).take(12).joinToString("\n")).apply()
    }
}
