package io.f7z.spiti.ui.commands

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.CommandPalette
import io.f7z.spiti.domain.views.CommandSearchItem
import io.f7z.spiti.extensionpoints.PluginCommandOutcome

internal data class WorkspaceCommand(
    val target: LauncherTarget,
    val title: String,
    val category: String,
    val subtitle: String? = null,
    val perform: ((String?) -> PluginCommandOutcome)? = null,
) {
    val item: CommandSearchItem = CommandSearchItem(target.historyId, title, category, subtitle)
}

@Composable
internal fun WorkspaceCommandPalette(
    commands: List<WorkspaceCommand>,
    recent: List<String>,
    query: TextFieldValue,
    onQueryChange: (TextFieldValue) -> Unit,
    onRun: (LauncherTarget) -> Unit,
    onAssignShortcut: (ShortcutAssignment) -> Unit,
    onDismiss: () -> Unit,
) {
    var selectedId by remember { mutableStateOf<String?>(null) }
    val commandsById = commands.associateBy { it.item.id }
    val matches = CommandPalette.filter(commands.map { it.item }, query.text, recent)
    val selection = selectedId?.takeIf { id -> matches.any { it.item.id == id } } ?: matches.firstOrNull()?.item?.id
    val focus = remember { FocusRequester() }
    val list = rememberLazyListState()

    fun runSelection() {
        selection?.let(commandsById::get)?.target?.let(onRun)
    }

    LaunchedEffect(selection) {
        val index = matches.indexOfFirst { it.item.id == selection }
        if (index >= 0 && list.layoutInfo.visibleItemsInfo.none { it.index == index }) {
            list.scrollToItem(index)
        }
    }

    Column(modifier = Modifier.fillMaxSize().padding(vertical = 12.dp).testTag("command-palette")) {
        OutlinedTextField(
            value = query,
            onValueChange = { onQueryChange(it); selectedId = null },
            label = { Text("Find a command") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { runSelection() }),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp)
                .focusRequester(focus)
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                    when (event.key) {
                        Key.DirectionDown -> { selectedId = CommandPalette.move(selection, 1, matches); true }
                        Key.DirectionUp -> { selectedId = CommandPalette.move(selection, -1, matches); true }
                        Key.Enter, Key.NumPadEnter -> {
                            if (event.nativeKeyEvent.repeatCount == 0) runSelection()
                            true
                        }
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
            LazyColumn(state = list, contentPadding = PaddingValues(top = 8.dp)) {
                items(matches, key = { it.item.id }) { match ->
                    val item = match.item
                    val isSelected = item.id == selection
                    val target = commandsById.getValue(item.id).target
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
                        trailingContent = {
                            IconButton(onClick = { onAssignShortcut(ShortcutAssignment(target, item.title)) }) {
                                Icon(Icons.Default.Keyboard, contentDescription = "Assign shortcut to ${item.title}")
                            }
                        },
                        colors = ListItemDefaults.colors(
                            containerColor = if (isSelected) MaterialTheme.colorScheme.secondaryContainer
                            else MaterialTheme.colorScheme.surface,
                        ),
                        modifier = Modifier.semantics { selected = isSelected }
                            .clickable { onRun(target) }.testTag("command-${item.id}"),
                    )
                }
            }
        }
    }
}

internal class CommandHistory(context: Context, private val groupId: String) {
    private val preferences = context.getSharedPreferences("command-history", Context.MODE_PRIVATE)

    fun read(): List<String> = preferences.getString(groupId, null).orEmpty().lineSequence()
        .filter(String::isNotBlank).take(12).toList()

    fun record(id: String) {
        preferences.edit().putString(groupId, (listOf(id) + read().filterNot { it == id }).take(12).joinToString("\n")).apply()
    }
}
