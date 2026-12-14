package io.f7z.spiti.ui.shell

import android.content.Intent
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.ClickableText
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.EditNote
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Phone
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.ProseSegment
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.markdown.StandaloneImageSegment
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.views.QuickOpenItem
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.WorkspaceCalendarItem
import io.f7z.spiti.domain.views.WorkspaceTodoPageGroup
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

private val RESERVED_DISPLAY_PROPERTIES = setOf(
    "pinned",
    "lock",
    "locked_by",
    "locked by",
    "created_at",
    "icon",
)

@Composable
fun WorkspaceShellScreen(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    onOpenSettings: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var showSearchDialog by rememberSaveable { mutableStateOf(false) }
    var searchInitialQuery by rememberSaveable { mutableStateOf("") }

    val openSearchWith: (String) -> Unit = { query ->
        searchInitialQuery = query
        showSearchDialog = true
    }

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val isExpandedLayout = maxWidth >= 600.dp

        if (isExpandedLayout) {
            PermanentNavigationDrawer(
                drawerContent = {
                    PermanentDrawerSheet(
                        modifier = Modifier.width(300.dp),
                    ) {
                        SidebarTreeContent(
                            state = state,
                            store = store,
                            onSelectDestination = { dest -> store.selectDestination(dest) },
                            onCreateNote = { dir -> store.createNote(inDirectory = dir) },
                            onOpenSettings = onOpenSettings,
                            onManageGroups = onOpenSettings,
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    state = state,
                    showMenuButton = false,
                    onOpenSidebar = {},
                    onOpenSearch = { openSearchWith("") },
                    onOpenSearchTag = { tag -> openSearchWith("#$tag") },
                    onOpenSettings = onOpenSettings,
                )
            }
        } else {
            val drawerState = rememberDrawerState(initialValue = DrawerValue.Closed)
            ModalNavigationDrawer(
                drawerState = drawerState,
                drawerContent = {
                    ModalDrawerSheet(
                        modifier = Modifier.width(310.dp),
                    ) {
                        SidebarTreeContent(
                            state = state,
                            store = store,
                            onSelectDestination = { dest ->
                                store.selectDestination(dest)
                                scope.launch { drawerState.close() }
                            },
                            onCreateNote = { dir ->
                                store.createNote(inDirectory = dir)
                                scope.launch { drawerState.close() }
                            },
                            onOpenSettings = {
                                scope.launch { drawerState.close() }
                                onOpenSettings()
                            },
                            onManageGroups = {
                                scope.launch { drawerState.close() }
                                onOpenSettings()
                            },
                        )
                    }
                },
            ) {
                ShellMainContent(
                    store = store,
                    state = state,
                    showMenuButton = true,
                    onOpenSidebar = { scope.launch { drawerState.open() } },
                    onOpenSearch = { openSearchWith("") },
                    onOpenSearchTag = { tag -> openSearchWith("#$tag") },
                    onOpenSettings = onOpenSettings,
                )
            }
        }
    }

    if (showSearchDialog) {
        QuickSearchDialog(
            initialQuery = searchInitialQuery,
            state = state,
            store = store,
            onDismiss = { showSearchDialog = false },
            onSelectNote = { path ->
                showSearchDialog = false
                store.openNote(path)
            },
        )
    }

    val error = state.errorMessage
    if (error != null) {
        AlertDialog(
            onDismissRequest = { store.clearError() },
            title = { Text("Spiti+") },
            text = { Text(error) },
            confirmButton = {
                TextButton(onClick = { store.clearError() }) {
                    Text("OK")
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ShellMainContent(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    showMenuButton: Boolean,
    onOpenSidebar: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenSearchTag: (String) -> Unit,
    onOpenSettings: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val activeNotePath = state.destination.activeNotePath
    val persistedMarkdown = activeNotePath?.let { state.notesMap[it] }.orEmpty()
    val parsedDoc = remember(persistedMarkdown) { NoteDocument(persistedMarkdown) }
    val activeView = remember(state.destination, state.allSavedViews) {
        val viewId = (state.destination as? WorkspaceDestination.SavedViewDest)?.viewId
        if (viewId != null) {
            state.allSavedViews.firstOrNull { it.id == viewId }
                ?: SavedView.defaultHouseholdViews.firstOrNull { it.id == viewId }
        } else {
            null
        }
    }

    var overflowExpanded by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var commitEditorRequest by remember { mutableStateOf(0) }

    val topTitle = remember(state.destination, state.resolvedGroupTitle, parsedDoc, activeView) {
        when (val dest = state.destination) {
            WorkspaceDestination.Home -> state.resolvedGroupTitle
            WorkspaceDestination.Agent -> "Agent"
            is WorkspaceDestination.SavedViewDest -> activeView?.title ?: "View"
            is WorkspaceDestination.Note -> {
                val title = parsedDoc.title?.takeIf { it.isNotBlank() }
                    ?: WorkspacePath.displayName(dest.path)
                if (parsedDoc.icon != null) "${parsedDoc.icon} $title" else title
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = topTitle,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                navigationIcon = {
                    if (showMenuButton) {
                        IconButton(
                            onClick = onOpenSidebar,
                            modifier = Modifier.testTag("sidebar-open-button"),
                        ) {
                            Icon(Icons.Default.Menu, contentDescription = "Open sidebar")
                        }
                    }
                },
                actions = {
                    IconButton(
                        onClick = onOpenSearch,
                        modifier = Modifier.testTag("shell-search-button"),
                    ) {
                        Icon(Icons.Default.Search, contentDescription = "Search")
                    }

                    val targetDir = activeNotePath?.let { path ->
                        if (path.equals(WorkspacePath.ROOT_README, ignoreCase = true)) ""
                        else WorkspacePath.parentDirectory(path)
                    }.orEmpty()
                    IconButton(
                        onClick = { store.createNote(inDirectory = targetDir) },
                        modifier = Modifier.testTag("shell-new-note-button"),
                    ) {
                        Icon(Icons.Default.EditNote, contentDescription = "Create note")
                    }

                    if (activeNotePath != null && state.notesMap.containsKey(activeNotePath)) {
                        if (!parsedDoc.isLocked) {
                            TextButton(
                                onClick = {
                                    if (state.isEditingNote) {
                                        commitEditorRequest++
                                    } else {
                                        store.setEditingMode(true)
                                    }
                                },
                                modifier = Modifier.testTag("note-edit-toggle"),
                            ) {
                                Text(if (state.isEditingNote) "Done" else "Edit")
                            }
                        }

                        Box {
                            IconButton(
                                onClick = { overflowExpanded = true },
                                modifier = Modifier.testTag("note-more-menu"),
                            ) {
                                Icon(Icons.Default.MoreVert, contentDescription = "Note actions")
                            }
                            DropdownMenu(
                                expanded = overflowExpanded,
                                onDismissRequest = { overflowExpanded = false },
                            ) {
                                if (!parsedDoc.isLocked) {
                                    DropdownMenuItem(
                                        text = { Text(if (parsedDoc.isPinned) "Unpin" else "Pin") },
                                        leadingIcon = { Icon(Icons.Default.PushPin, contentDescription = null) },
                                        onClick = {
                                            overflowExpanded = false
                                            store.togglePin(activeNotePath)
                                        },
                                    )
                                }
                                val rosterLookup = remember(state.roster) {
                                    state.roster?.let {
                                        io.f7z.spiti.domain.markdown.RosterLookup(
                                            currentMemberId = it.currentMemberId,
                                            members = it.members.map { m ->
                                                io.f7z.spiti.domain.markdown.RosterMember(m.id, m.name, m.detail, m.active)
                                            },
                                        )
                                    }
                                }
                                if (!parsedDoc.isLocked || parsedDoc.canBeUnlocked(rosterLookup, state.resolvedDisplayName)) {
                                    DropdownMenuItem(
                                        text = { Text(if (parsedDoc.isLocked) "Unlock Note" else "Lock Note") },
                                        leadingIcon = {
                                            Icon(
                                                if (parsedDoc.isLocked) Icons.Default.LockOpen else Icons.Default.Lock,
                                                contentDescription = null,
                                            )
                                        },
                                        onClick = {
                                            overflowExpanded = false
                                            store.toggleLock(activeNotePath)
                                        },
                                    )
                                }
                                val noteDeepLink = state.activeGroupId?.let { gid ->
                                    NotesInviteLinkParser.buildNoteDeepLinkUrl(groupId = gid, path = activeNotePath)
                                }
                                if (noteDeepLink != null) {
                                    DropdownMenuItem(
                                        text = { Text("Copy Note Link") },
                                        leadingIcon = { Icon(Icons.Default.Share, contentDescription = null) },
                                        onClick = {
                                            overflowExpanded = false
                                            clipboard.setText(AnnotatedString(noteDeepLink))
                                        },
                                    )
                                }
                                if (!activeNotePath.equals(WorkspacePath.ROOT_README, ignoreCase = true) && !parsedDoc.isLocked) {
                                    DropdownMenuItem(
                                        text = { Text("Delete Note", color = MaterialTheme.colorScheme.error) },
                                        leadingIcon = {
                                            Icon(
                                                Icons.Default.Delete,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.error,
                                            )
                                        },
                                        onClick = {
                                            overflowExpanded = false
                                            showDeleteConfirm = true
                                        },
                                    )
                                }
                            }
                        }
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            if (state.syncStatus == SyncStatus.APPROVAL_REQUIRED) {
                Surface(
                    color = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.onErrorContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(Icons.Default.Warning, contentDescription = null, modifier = Modifier.size(20.dp))
                        Text(
                            text = "This device was removed from the group and can't sync.",
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = onOpenSettings) {
                            Text("Groups")
                        }
                    }
                }
            } else if (state.statusBanner != null) {
                Surface(
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = state.statusBanner,
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(
                            onClick = { store.clearStatusBanner() },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Dismiss", modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }

            if (activeNotePath != null && state.collaborators.isNotEmpty()) {
                val summary = state.collaborators.joinToString(", ") { c ->
                    if (c.editing) "${c.name} (editing)" else c.name
                }
                Surface(
                    color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = "Also here: $summary",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                    )
                }
            }

            when (val dest = state.destination) {
                WorkspaceDestination.Home -> {
                    NoteDetailPane(
                        notePath = WorkspacePath.ROOT_README,
                        persistedMarkdown = state.notesMap[WorkspacePath.ROOT_README].orEmpty(),
                        state = state,
                        store = store,
                        commitEditorRequest = commitEditorRequest,
                        onOpenTag = onOpenSearchTag,
                    )
                }
                is WorkspaceDestination.Note -> {
                    NoteDetailPane(
                        notePath = dest.path,
                        persistedMarkdown = state.notesMap[dest.path].orEmpty(),
                        state = state,
                        store = store,
                        commitEditorRequest = commitEditorRequest,
                        onOpenTag = onOpenSearchTag,
                    )
                }
                WorkspaceDestination.Agent -> {
                    AgentPlaceholderPane(state = state)
                }
                is WorkspaceDestination.SavedViewDest -> {
                    if (activeView != null) {
                        SavedViewPane(
                            view = activeView,
                            state = state,
                            store = store,
                        )
                    } else {
                        Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("View not found", style = MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            }
        }
    }

    if (showDeleteConfirm && activeNotePath != null) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("Delete \"${parsedDoc.title ?: WorkspacePath.displayName(activeNotePath)}\"?") },
            text = { Text("This deletes the note for everyone in this household.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        showDeleteConfirm = false
                        store.deleteNotes(listOf(activeNotePath))
                    },
                ) {
                    Text("Delete", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteConfirm = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NoteDetailPane(
    notePath: String,
    persistedMarkdown: String,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    commitEditorRequest: Int,
    onOpenTag: (String) -> Unit,
) {
    val doc = remember(persistedMarkdown) { NoteDocument(persistedMarkdown) }
    val isEditing = state.isEditingNote && !doc.isLocked

    if (isEditing) {
        NoteEditorPane(
            notePath = notePath,
            persistedDoc = doc,
            commitEditorRequest = commitEditorRequest,
            onSaveBody = { nextBody ->
                val rebuilt = doc.replacingBody(nextBody)
                store.saveNote(notePath, rebuilt)
            },
            onFinishEditing = { nextBody ->
                val rebuilt = doc.replacingBody(nextBody)
                store.saveNote(notePath, rebuilt)
                store.setEditingMode(false)
            },
        )
    } else {
        NoteReaderPane(
            notePath = notePath,
            doc = doc,
            state = state,
            store = store,
            onOpenTag = onOpenTag,
        )
    }
}

@Composable
private fun NoteEditorPane(
    notePath: String,
    persistedDoc: NoteDocument,
    commitEditorRequest: Int,
    onSaveBody: (String) -> Unit,
    onFinishEditing: (String) -> Unit,
) {
    var fieldValue by remember(notePath) {
        mutableStateOf(
            TextFieldValue(
                text = persistedDoc.body,
                selection = TextRange(persistedDoc.body.length),
            )
        )
    }
    var hasDirtyEdit by remember(notePath) { mutableStateOf(false) }

    // Apply external/remote body updates only while the user has no unpushed local draft edits.
    LaunchedEffect(persistedDoc.body) {
        if (!hasDirtyEdit && fieldValue.text != persistedDoc.body) {
            fieldValue = TextFieldValue(
                text = persistedDoc.body,
                selection = TextRange(persistedDoc.body.length),
            )
        }
    }

    // Debounced auto-save while editing.
    LaunchedEffect(fieldValue.text, notePath) {
        if (hasDirtyEdit && fieldValue.text != persistedDoc.body) {
            delay(450)
            onSaveBody(fieldValue.text)
            hasDirtyEdit = false
        }
    }

    // Immediate save + exit editing when TopBar "Done" is tapped.
    LaunchedEffect(commitEditorRequest) {
        if (commitEditorRequest > 0) {
            onFinishEditing(fieldValue.text)
            hasDirtyEdit = false
        }
    }

    // Flush unsaved edits when leaving the screen/note.
    DisposableEffect(notePath) {
        onDispose {
            if (hasDirtyEdit && fieldValue.text != persistedDoc.body) {
                onSaveBody(fieldValue.text)
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .imePadding(),
    ) {
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EditorSnippetChip(label = "H1") {
                    fieldValue = insertSnippet(fieldValue, "# ")
                    hasDirtyEdit = true
                }
                EditorSnippetChip(label = "Todo") {
                    fieldValue = insertSnippet(fieldValue, "- [ ] ")
                    hasDirtyEdit = true
                }
                EditorSnippetChip(label = "Bullet") {
                    fieldValue = insertSnippet(fieldValue, "- ")
                    hasDirtyEdit = true
                }
                EditorSnippetChip(label = "#Tag") {
                    fieldValue = insertSnippet(fieldValue, "#")
                    hasDirtyEdit = true
                }
                Spacer(modifier = Modifier.weight(1f))
                TextButton(
                    onClick = {
                        hasDirtyEdit = false
                        onFinishEditing(fieldValue.text)
                    },
                    modifier = Modifier.testTag("note-editor-done"),
                ) {
                    Text("Done")
                }
            }
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        OutlinedTextField(
            value = fieldValue,
            onValueChange = {
                fieldValue = it
                hasDirtyEdit = true
            },
            placeholder = { Text("Start writing in Markdown\u2026") },
            textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.SansSerif),
            modifier = Modifier
                .fillMaxSize()
                .padding(16.dp)
                .testTag("note-editor-field"),
        )
    }
}

@Composable
private fun EditorSnippetChip(
    label: String,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = MaterialTheme.colorScheme.secondaryContainer,
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSecondaryContainer,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
        )
    }
}

private fun insertSnippet(current: TextFieldValue, snippet: String): TextFieldValue {
    val start = minOf(current.selection.start, current.selection.end).coerceIn(0, current.text.length)
    val end = maxOf(current.selection.start, current.selection.end).coerceIn(0, current.text.length)
    val replaced = current.text.substring(0, start) + snippet + current.text.substring(end)
    val cursor = start + snippet.length
    return TextFieldValue(text = replaced, selection = TextRange(cursor))
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NoteReaderPane(
    notePath: String,
    doc: NoteDocument,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onOpenTag: (String) -> Unit,
) {
    val segmented = remember(doc.body) { SegmentedDocumentCodec.parse(doc.body) }
    val displayTitle = segmented.title.ifBlank { WorkspacePath.displayName(notePath) }
    val hiddenKeysLower = remember(state.autoHidePropertyKeys) {
        state.autoHidePropertyKeys.map { it.lowercase(Locale.ROOT) }.toSet()
    }
    val allDisplayProps = remember(doc.properties) {
        doc.properties.filterNot { it.key.lowercase(Locale.ROOT) in RESERVED_DISPLAY_PROPERTIES }
    }
    val visibleProps = remember(allDisplayProps, hiddenKeysLower) {
        allDisplayProps.filterNot { it.key.lowercase(Locale.ROOT) in hiddenKeysLower }
    }
    val autoHiddenProps = remember(allDisplayProps, hiddenKeysLower) {
        allDisplayProps.filter { it.key.lowercase(Locale.ROOT) in hiddenKeysLower }
    }
    var revealAutoHidden by remember(notePath) { mutableStateOf(false) }

    val childCards = remember(notePath, doc.body, state.index) {
        state.index.directoryCards(notePath, doc.body)
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .testTag("note-reader-list"),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "note-header") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (doc.icon != null) {
                        Text(text = doc.icon!!, style = MaterialTheme.typography.headlineMedium)
                    }
                    Text(
                        text = displayTitle,
                        style = MaterialTheme.typography.headlineMedium,
                        fontWeight = FontWeight.Bold,
                    )
                }

                if (doc.isLocked || notePath in state.pendingPaths) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (doc.isLocked) {
                            Surface(
                                color = MaterialTheme.colorScheme.secondaryContainer,
                                shape = RoundedCornerShape(999.dp),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(Icons.Default.Lock, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text("Locked", style = MaterialTheme.typography.labelSmall)
                                }
                            }
                        }
                        if (notePath in state.pendingPaths) {
                            Surface(
                                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                shape = RoundedCornerShape(999.dp),
                            ) {
                                Text(
                                    text = "Pending sync",
                                    style = MaterialTheme.typography.labelSmall,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                )
                            }
                        }
                    }
                }
            }
        }

        if (visibleProps.isNotEmpty() || autoHiddenProps.isNotEmpty()) {
            item(key = "note-properties") {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        val shown = if (revealAutoHidden) allDisplayProps else visibleProps
                        shown.forEach { prop ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = prop.key,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.widthIn(min = 96.dp, max = 140.dp),
                                )
                                Text(
                                    text = formatPropertyValue(prop.value),
                                    style = MaterialTheme.typography.bodyMedium,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                        if (autoHiddenProps.isNotEmpty()) {
                            Text(
                                text = if (revealAutoHidden) {
                                    "Hide ${autoHiddenProps.size} hidden properties"
                                } else {
                                    "Show ${autoHiddenProps.size} hidden properties"
                                },
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier
                                    .clickable { revealAutoHidden = !revealAutoHidden }
                                    .padding(top = 2.dp),
                            )
                        }
                    }
                }
            }
        }

        if (segmented.segments.isEmpty()) {
            item(key = "note-empty") {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(18.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(
                            text = "This note is empty.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (!doc.isLocked) {
                            OutlinedButton(onClick = { store.setEditingMode(true) }) {
                                Text("Edit Note")
                            }
                        }
                    }
                }
            }
        } else {
            items(
                items = segmented.segments,
                key = { it.id },
            ) { segment ->
                when (segment) {
                    is ProseSegment -> {
                        ProseSegmentBlock(
                            markdown = segment.markdown,
                            sourcePath = notePath,
                            state = state,
                            onOpenNote = { target -> store.openNote(target) },
                            onOpenTag = onOpenTag,
                        )
                    }
                    is ChecklistSegment -> {
                        ChecklistSegmentBlock(
                            segment = segment,
                            locked = doc.isLocked,
                            sourcePath = notePath,
                            state = state,
                            onToggle = { itemId -> store.toggleChecklistItem(notePath, itemId, segmented) },
                            onOpenNote = { target -> store.openNote(target) },
                        )
                    }
                    is StandaloneImageSegment -> {
                        StandaloneImageBlock(
                            segment = segment,
                            sourcePath = notePath,
                            assetRevision = state.assetRevision,
                            readAssetBytes = { assetPath -> store.readAssetBytes(assetPath) },
                        )
                    }
                }
            }
        }

        if (childCards.isNotEmpty()) {
            item(key = "child-cards-header") {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    HorizontalDivider(
                        color = MaterialTheme.colorScheme.outlineVariant,
                        modifier = Modifier.padding(top = 8.dp),
                    )
                    Text(
                        text = "In this folder",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            items(
                items = childCards,
                key = { "card-${it.path}" },
            ) { entry ->
                NoteSummaryCard(
                    entry = entry,
                    onClick = { store.openNote(entry.path) },
                )
            }
        }
    }
}

@Suppress("DEPRECATION")
@Composable
private fun ProseSegmentBlock(
    markdown: String,
    sourcePath: String,
    state: WorkspaceUiState,
    onOpenNote: (String) -> Unit,
    onOpenTag: (String) -> Unit,
) {
    val uriHandler = LocalUriHandler.current
    val lines = remember(markdown) { markdown.split('\n') }
    val primaryColor = MaterialTheme.colorScheme.primary
    val codeBg = MaterialTheme.colorScheme.surfaceContainerHigh

    val blocks = remember(lines) { groupMarkdownLines(lines) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        blocks.forEach { block ->
            when (block) {
                is RenderedBlock.Code -> {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainer,
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = block.code,
                            style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            modifier = Modifier.padding(12.dp),
                        )
                    }
                }
                is RenderedBlock.Line -> {
                    val trimmed = block.text.trim()
                    if (trimmed.isEmpty()) {
                        Spacer(modifier = Modifier.height(4.dp))
                    } else {
                        val headingLevel = countLeadingHashes(trimmed)
                        val isQuote = trimmed.startsWith("> ")
                        val bulletPrefix = detectBulletPrefix(trimmed)

                        val contentText = when {
                            headingLevel in 1..6 -> trimmed.drop(headingLevel + 1).trim()
                            isQuote -> trimmed.drop(2).trim()
                            bulletPrefix != null -> trimmed.drop(bulletPrefix.rawLength).trim()
                            else -> trimmed
                        }
                        val style = when (headingLevel) {
                            1 -> MaterialTheme.typography.headlineMedium.copy(fontWeight = FontWeight.Bold)
                            2 -> MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.SemiBold)
                            3 -> MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold)
                            4, 5, 6 -> MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold)
                            else -> if (isQuote) {
                                MaterialTheme.typography.bodyLarge.copy(
                                    fontStyle = FontStyle.Italic,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            } else {
                                MaterialTheme.typography.bodyLarge
                            }
                        }
                        val annotated = remember(contentText, primaryColor, codeBg, state.notesMap) {
                            buildInlineMarkdownAnnotated(
                                line = contentText,
                                sourcePath = sourcePath,
                                notesMap = state.notesMap,
                                primaryColor = primaryColor,
                                codeBg = codeBg,
                            )
                        }

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .then(
                                    if (isQuote) {
                                        Modifier
                                            .border(
                                                width = 2.dp,
                                                color = MaterialTheme.colorScheme.outline,
                                                shape = RoundedCornerShape(4.dp),
                                            )
                                            .padding(horizontal = 12.dp, vertical = 6.dp)
                                    } else {
                                        Modifier
                                    }
                                ),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (bulletPrefix != null) {
                                Text(
                                    text = bulletPrefix.marker,
                                    style = style,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            ClickableText(
                                text = annotated,
                                style = style.copy(color = MaterialTheme.colorScheme.onSurface),
                                modifier = Modifier.weight(1f),
                                onClick = { offset ->
                                    annotated.getStringAnnotations(tag = "TAG", start = offset, end = offset)
                                        .firstOrNull()?.let { ann ->
                                            onOpenTag(ann.item)
                                            return@ClickableText
                                        }
                                    annotated.getStringAnnotations(tag = "NOTE", start = offset, end = offset)
                                        .firstOrNull()?.let { ann ->
                                            onOpenNote(ann.item)
                                            return@ClickableText
                                        }
                                    annotated.getStringAnnotations(tag = "URL", start = offset, end = offset)
                                        .firstOrNull()?.let { ann ->
                                            runCatching { uriHandler.openUri(ann.item) }
                                        }
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ChecklistSegmentBlock(
    segment: ChecklistSegment,
    locked: Boolean,
    sourcePath: String,
    state: WorkspaceUiState,
    onToggle: (String) -> Unit,
    onOpenNote: (String) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        segment.items.forEach { item ->
            val targetNote = item.linkTarget?.let { raw ->
                resolveChecklistLinkPath(raw, sourcePath, state.notesMap.keys)
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = (item.indentLevel * 18).dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(enabled = !locked || targetNote != null) {
                        if (targetNote != null) {
                            onOpenNote(targetNote)
                        } else if (!locked) {
                            onToggle(item.id)
                        }
                    }
                    .padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Checkbox(
                    checked = item.isChecked,
                    onCheckedChange = { if (!locked) onToggle(item.id) },
                    enabled = !locked,
                    modifier = Modifier.testTag("checklist-checkbox-${item.id}"),
                )
                val label = item.wikilinkAlias?.takeIf { it.isNotBlank() }
                    ?: item.title.ifBlank { item.linkTarget ?: "" }
                val primaryColor = MaterialTheme.colorScheme.primary
                val codeBg = MaterialTheme.colorScheme.surfaceContainerHigh
                val annotated = remember(label, item.isChecked, targetNote, primaryColor, codeBg) {
                    buildInlineMarkdownAnnotated(
                        line = label,
                        sourcePath = sourcePath,
                        notesMap = state.notesMap,
                        primaryColor = primaryColor,
                        codeBg = codeBg,
                    )
                }
                Text(
                    text = annotated,
                    style = MaterialTheme.typography.bodyLarge.copy(
                        color = when {
                            item.isChecked -> MaterialTheme.colorScheme.onSurfaceVariant
                            targetNote != null -> MaterialTheme.colorScheme.primary
                            else -> MaterialTheme.colorScheme.onSurface
                        },
                        textDecoration = if (item.isChecked) TextDecoration.LineThrough else TextDecoration.None,
                    ),
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
}

@Composable
private fun StandaloneImageBlock(
    segment: StandaloneImageSegment,
    sourcePath: String,
    assetRevision: Int,
    readAssetBytes: (String) -> ByteArray?,
) {
    val resolvedPath = remember(segment.relativePath, sourcePath) {
        WorkspacePath.resolveAssetLink(segment.relativePath, sourcePath)
    }
    val bitmap = remember(resolvedPath, assetRevision) {
        resolvedPath?.let { path ->
            readAssetBytes(path)?.let { bytes ->
                runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }.getOrNull()
            }
        }
    }

    Card(
        shape = RoundedCornerShape(12.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier.fillMaxWidth(),
    ) {
        if (bitmap != null) {
            Column {
                Image(
                    bitmap = bitmap,
                    contentDescription = segment.altText.ifBlank { "Image" },
                    contentScale = ContentScale.FillWidth,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (segment.altText.isNotBlank()) {
                    Text(
                        text = segment.altText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            }
        } else {
            Text(
                text = segment.altText.ifBlank { "Attachment pending sync (${segment.relativePath})" },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(14.dp),
            )
        }
    }
}

@Composable
private fun SavedViewPane(
    view: SavedView,
    state: WorkspaceUiState,
    store: WorkspaceStore,
) {
    var filterQuery by remember(view.id) { mutableStateOf("") }
    val evalResult = remember(
        view,
        filterQuery,
        state.index,
        state.notesMap,
        state.roster,
        state.unseenPaths,
    ) {
        store.evaluateSavedView(view, extraSearch = filterQuery)
    }

    Column(modifier = Modifier.fillMaxSize()) {
        OutlinedTextField(
            value = filterQuery,
            onValueChange = { filterQuery = it },
            placeholder = { Text("Filter ${view.title.lowercase(Locale.ROOT)}\u2026") },
            leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
            trailingIcon = if (filterQuery.isNotEmpty()) {
                {
                    IconButton(onClick = { filterQuery = "" }) {
                        Icon(Icons.Default.Close, contentDescription = "Clear filter")
                    }
                }
            } else {
                null
            },
            singleLine = true,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
        )

        when (view.viewAs) {
            SavedViewPresentation.TODOS -> {
                TodosSavedViewList(
                    groups = evalResult.todoGroups,
                    onToggleItem = { pagePath, itemId -> store.toggleChecklistItem(pagePath, itemId) },
                    onOpenNote = { pagePath -> store.openNote(pagePath) },
                )
            }
            SavedViewPresentation.CALENDAR -> {
                CalendarSavedViewList(
                    items = evalResult.calendarItems,
                    onOpenNote = { pagePath -> store.openNote(pagePath) },
                )
            }
            SavedViewPresentation.CONTACTS -> {
                ContactsSavedViewList(
                    entries = evalResult.entries,
                    onOpenNote = { pagePath -> store.openNote(pagePath) },
                )
            }
            SavedViewPresentation.NOTES -> {
                NotesSavedViewList(
                    entries = evalResult.entries,
                    onOpenNote = { pagePath -> store.openNote(pagePath) },
                )
            }
        }
    }
}

@Composable
private fun TodosSavedViewList(
    groups: List<WorkspaceTodoPageGroup>,
    onToggleItem: (pagePath: String, itemId: String) -> Unit,
    onOpenNote: (String) -> Unit,
) {
    if (groups.isEmpty()) {
        EmptySavedViewMessage("No open todos")
        return
    }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        items(items = groups, key = { it.id }) { group ->
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onOpenNote(group.pagePath) },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (group.icon != null) {
                            Text(text = group.icon!!, style = MaterialTheme.typography.titleMedium)
                        }
                        Text(
                            text = group.title,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f),
                        )
                        val due = group.dueLabel()
                        if (due != null) {
                            Text(
                                text = due.text,
                                style = MaterialTheme.typography.labelSmall,
                                color = if (due.isOverdue) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Icon(
                            imageVector = Icons.Default.ChevronRight,
                            contentDescription = "Open ${group.title}",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    group.items.forEach { todo ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = (todo.indentLevel * 14).dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Checkbox(
                                checked = todo.isChecked,
                                onCheckedChange = { onToggleItem(group.pagePath, todo.id) },
                            )
                            Text(
                                text = todo.displayText,
                                style = MaterialTheme.typography.bodyMedium,
                                textDecoration = if (todo.isChecked) TextDecoration.LineThrough else TextDecoration.None,
                                color = if (todo.isChecked) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CalendarSavedViewList(
    items: List<WorkspaceCalendarItem>,
    onOpenNote: (String) -> Unit,
) {
    if (items.isEmpty()) {
        EmptySavedViewMessage("No dated notes or events")
        return
    }
    val formatter = remember {
        DateTimeFormatter.ofPattern("EEE, MMM d", Locale.getDefault())
    }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(items = items, key = { it.id }) { item ->
            val dateText = remember(item.startEpochMs) {
                Instant.ofEpochMilli(item.startEpochMs)
                    .atZone(ZoneId.systemDefault())
                    .toLocalDate()
                    .format(formatter)
            }
            Card(
                onClick = { onOpenNote(item.pagePath) },
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.CalendarMonth,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = if (item.icon != null) "${item.icon} ${item.title}" else item.title,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "$dateText \u00b7 ${item.kind.badgeLabel}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
    }
}

@Composable
private fun ContactsSavedViewList(
    entries: List<WorkspaceEntrySummary>,
    onOpenNote: (String) -> Unit,
) {
    if (entries.isEmpty()) {
        EmptySavedViewMessage("No contacts yet")
        return
    }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(items = entries, key = { it.path }) { entry ->
            Card(
                onClick = { onOpenNote(entry.path) },
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Contacts,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = if (entry.icon != null) "${entry.icon} ${entry.title}" else entry.title,
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        val detail = listOfNotNull(entry.role, entry.phone, entry.email).joinToString(" \u00b7 ")
                        if (detail.isNotEmpty()) {
                            Text(
                                text = detail,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
    }
}

@Composable
private fun NotesSavedViewList(
    entries: List<WorkspaceEntrySummary>,
    onOpenNote: (String) -> Unit,
) {
    if (entries.isEmpty()) {
        EmptySavedViewMessage("No matching notes")
        return
    }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(items = entries, key = { it.path }) { entry ->
            NoteSummaryCard(entry = entry, onClick = { onOpenNote(entry.path) })
        }
    }
}

@Composable
private fun NoteSummaryCard(
    entry: WorkspaceEntrySummary,
    onClick: () -> Unit,
) {
    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = if (entry.icon != null) "${entry.icon} ${entry.title}" else entry.title,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )
            val preview = entry.shortDescription ?: entry.preview
            if (!preview.isNullOrBlank()) {
                Text(
                    text = preview,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (!entry.directoryLabel.isNullOrBlank()) {
                Text(
                    text = entry.directoryLabel!!,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun EmptySavedViewMessage(message: String) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(32.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = message,
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun AgentPlaceholderPane(state: WorkspaceUiState) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Card(
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
            modifier = Modifier.widthIn(max = 460.dp),
        ) {
            Column(
                modifier = Modifier.padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.AutoAwesome,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Text(
                        text = "Household Agent",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Text(
                    text = "Ask questions and organize \"${state.resolvedGroupTitle}\" notes with your household assistant.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = "Endpoint: ${AgentAuthSigning.DEFAULT_BASE_URL}",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QuickSearchDialog(
    initialQuery: String,
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onDismiss: () -> Unit,
    onSelectNote: (String) -> Unit,
) {
    var query by remember { mutableStateOf(initialQuery) }
    val rankedResults = remember(query, state.index, state.notesMap) {
        val trimmed = query.trim()
        if (trimmed.startsWith("#")) {
            state.index.search(
                query = "",
                selectedTags = setOf(trimmed.drop(1)),
                textForPath = { state.notesMap[it].orEmpty() },
            ).map { entry -> entry.path to entry.title }
        } else {
            val quick = store.quickSearch(query).mapNotNull { item ->
                when (val k = item.kind) {
                    is QuickOpenItem.Kind.Note -> k.path to k.title
                    else -> null
                }
            }
            if (trimmed.isEmpty() || quick.isNotEmpty()) {
                quick
            } else {
                state.index.search(
                    query = trimmed,
                    selectedTags = emptySet(),
                    textForPath = { state.notesMap[it].orEmpty() },
                ).map { entry -> entry.path to entry.title }
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("Search Notes") },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.Default.Close, contentDescription = "Close search")
                        }
                    },
                )
            },
        ) { innerPadding ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    placeholder = { Text("Title, path, or #tag\u2026") },
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(items = rankedResults, key = { it.first }) { (path, title) ->
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainerLow,
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .clickable { onSelectNote(path) },
                        ) {
                            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                                Text(text = title, style = MaterialTheme.typography.titleSmall)
                                Text(
                                    text = path,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private sealed interface RenderedBlock {
    data class Line(val text: String) : RenderedBlock
    data class Code(val code: String) : RenderedBlock
}

private fun groupMarkdownLines(lines: List<String>): List<RenderedBlock> {
    val result = mutableListOf<RenderedBlock>()
    var i = 0
    while (i < lines.size) {
        val trimmed = lines[i].trimStart()
        if (trimmed.startsWith("```")) {
            val buf = mutableListOf<String>()
            i++
            while (i < lines.size && !lines[i].trimStart().startsWith("```")) {
                buf.add(lines[i])
                i++
            }
            if (i < lines.size) i++
            result.add(RenderedBlock.Code(buf.joinToString("\n")))
        } else {
            result.add(RenderedBlock.Line(lines[i]))
            i++
        }
    }
    return result
}

private fun countLeadingHashes(trimmed: String): Int {
    var count = 0
    while (count < trimmed.length && count < 6 && trimmed[count] == '#') count++
    return if (count in 1..6 && count < trimmed.length && trimmed[count] == ' ') count else 0
}

private data class BulletPrefix(val marker: String, val rawLength: Int)

private fun detectBulletPrefix(trimmed: String): BulletPrefix? {
    if (trimmed.startsWith("- ") || trimmed.startsWith("* ")) {
        return BulletPrefix("\u2022", 2)
    }
    val dotIdx = trimmed.indexOf(". ")
    if (dotIdx in 1..3 && trimmed.substring(0, dotIdx).all { it.isDigit() }) {
        return BulletPrefix(trimmed.substring(0, dotIdx + 1), dotIdx + 2)
    }
    return null
}

private val INLINE_TOKEN_REGEX = Regex(
    """(`[^`\r\n]+`|\*\*[^*\r\n]+\*\*|\[\[[^\]\r\n]+\]\]|\[[^\]\r\n]+\]\([^)\r\n]+\)|https?://\S+)"""
)

private fun buildInlineMarkdownAnnotated(
    line: String,
    sourcePath: String,
    notesMap: Map<String, String>,
    primaryColor: androidx.compose.ui.graphics.Color,
    codeBg: androidx.compose.ui.graphics.Color,
): AnnotatedString {
    val hashtags = WorkspaceHashtags.spans(line)
    val builder = AnnotatedString.Builder()
    var cursor = 0

    fun appendPlainSegment(start: Int, end: Int) {
        if (start >= end) return
        val segmentBase = builder.length
        builder.append(line.substring(start, end))
        for (span in hashtags) {
            if (span.range.start >= start && span.range.endExclusive <= end) {
                val aStart = segmentBase + (span.range.start - start)
                val aEnd = segmentBase + (span.range.endExclusive - start)
                builder.addStyle(
                    SpanStyle(color = primaryColor, fontWeight = FontWeight.Medium),
                    start = aStart,
                    end = aEnd,
                )
                builder.addStringAnnotation(tag = "TAG", annotation = span.tag, start = aStart, end = aEnd)
            }
        }
    }

    for (match in INLINE_TOKEN_REGEX.findAll(line)) {
        val mStart = match.range.first
        val mEnd = match.range.last + 1
        if (mStart < cursor) continue
        appendPlainSegment(cursor, mStart)

        val token = match.value
        when {
            token.startsWith("`") && token.endsWith("`") && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val startIdx = builder.length
                builder.append(inner)
                builder.addStyle(
                    SpanStyle(fontFamily = FontFamily.Monospace, background = codeBg),
                    start = startIdx,
                    end = startIdx + inner.length,
                )
            }
            token.startsWith("**") && token.endsWith("**") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val startIdx = builder.length
                builder.append(inner)
                builder.addStyle(
                    SpanStyle(fontWeight = FontWeight.Bold),
                    start = startIdx,
                    end = startIdx + inner.length,
                )
            }
            token.startsWith("[[") && token.endsWith("]]") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val pipeIdx = inner.indexOf('|')
                val rawTarget = if (pipeIdx >= 0) inner.substring(0, pipeIdx).trim() else inner.trim()
                val label = if (pipeIdx >= 0) inner.substring(pipeIdx + 1).trim().ifEmpty { rawTarget } else rawTarget
                val resolved = resolveChecklistLinkPath(rawTarget, sourcePath, notesMap.keys)
                val startIdx = builder.length
                builder.append(label)
                if (resolved != null) {
                    builder.addStyle(
                        SpanStyle(color = primaryColor, textDecoration = TextDecoration.Underline),
                        start = startIdx,
                        end = startIdx + label.length,
                    )
                    builder.addStringAnnotation(
                        tag = "NOTE",
                        annotation = resolved,
                        start = startIdx,
                        end = startIdx + label.length,
                    )
                }
            }
            token.startsWith("[") -> {
                val closeBracket = token.indexOf("](")
                if (closeBracket > 0 && token.endsWith(")")) {
                    val rawLabel = token.substring(1, closeBracket)
                    val target = token.substring(closeBracket + 2, token.length - 1)
                    val displayLabel = if (target.startsWith("household-member:") && rawLabel.startsWith("@")) {
                        rawLabel
                    } else {
                        rawLabel
                    }
                    val startIdx = builder.length
                    builder.append(displayLabel)
                    if (target.startsWith("household-member:")) {
                        builder.addStyle(
                            SpanStyle(color = primaryColor, fontWeight = FontWeight.Medium),
                            start = startIdx,
                            end = startIdx + displayLabel.length,
                        )
                    } else if (WorkspacePath.isExternalURL(target)) {
                        builder.addStyle(
                            SpanStyle(color = primaryColor, textDecoration = TextDecoration.Underline),
                            start = startIdx,
                            end = startIdx + displayLabel.length,
                        )
                        builder.addStringAnnotation(
                            tag = "URL",
                            annotation = target,
                            start = startIdx,
                            end = startIdx + displayLabel.length,
                        )
                    } else {
                        val resolved = resolveChecklistLinkPath(target, sourcePath, notesMap.keys)
                        if (resolved != null) {
                            builder.addStyle(
                                SpanStyle(color = primaryColor, textDecoration = TextDecoration.Underline),
                                start = startIdx,
                                end = startIdx + displayLabel.length,
                            )
                            builder.addStringAnnotation(
                                tag = "NOTE",
                                annotation = resolved,
                                start = startIdx,
                                end = startIdx + displayLabel.length,
                            )
                        }
                    }
                } else {
                    builder.append(token)
                }
            }
            token.startsWith("http://", ignoreCase = true) || token.startsWith("https://", ignoreCase = true) -> {
                val startIdx = builder.length
                builder.append(token)
                builder.addStyle(
                    SpanStyle(color = primaryColor, textDecoration = TextDecoration.Underline),
                    start = startIdx,
                    end = startIdx + token.length,
                )
                builder.addStringAnnotation(tag = "URL", annotation = token, start = startIdx, end = startIdx + token.length)
            }
            else -> builder.append(token)
        }
        cursor = mEnd
    }

    appendPlainSegment(cursor, line.length)
    return builder.toAnnotatedString()
}

private fun resolveChecklistLinkPath(
    rawTarget: String,
    fromSourcePath: String,
    existingPaths: Set<String>,
): String? {
    val resolved = WorkspacePath.resolveLink(rawTarget, fromSourcePath) ?: return null
    existingPaths.firstOrNull { it.equals(resolved, ignoreCase = true) }?.let { return it }
    val stemMatch = existingPaths.firstOrNull {
        WorkspacePath.fileStem(it).equals(rawTarget.trim(), ignoreCase = true)
    }
    return stemMatch
}

private fun formatPropertyValue(raw: String): String {
    if (MemberReference.id(raw) != null) {
        return "@${MemberReference.fallbackName(raw)}"
    }
    return raw
}
