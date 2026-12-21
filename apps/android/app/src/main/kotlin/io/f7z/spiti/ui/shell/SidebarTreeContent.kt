package io.f7z.spiti.ui.shell

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.automirrored.filled.DriveFileMove
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Extension
import androidx.compose.material.icons.filled.ExtensionOff
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.FolderCollapseWindow
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.ItemSorter
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.QuickActionSurface
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.ViewPresentation
import io.f7z.spiti.domain.workspace.SidebarUnseenKind
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceSidebarIconKind
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.domain.workspace.WorkspaceSidebarTree
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceDestination
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.views.SortDialog
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import java.time.Instant
import java.util.Locale

private sealed interface VisibleSidebarRow {
    val key: String
    val depth: Int

    data class Node(
        val node: WorkspaceSidebarNode,
        override val depth: Int,
    ) : VisibleSidebarRow {
        override val key: String get() = "tree-${node.id}"
    }

    data class ShowMore(
        val folderKey: String,
        val hiddenCount: Int,
        override val depth: Int,
    ) : VisibleSidebarRow {
        override val key: String get() = "show-more-$folderKey"
    }
}

@Composable
fun SidebarTreeContent(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onSelectDestination: (WorkspaceDestination) -> Unit,
    onCreateNote: (inDirectory: String) -> Unit,
    onOpenSettings: () -> Unit,
    onManageGroups: () -> Unit,
    onRunQuickAction: ((ResolvedQuickAction) -> Unit)? = null,
    onConfigureQuickActions: ((SettingsPathTarget) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    var expandedIds by remember(state.activeGroupId) { mutableStateOf(setOf<String>()) }
    var expandedCollapsedFolders by remember(state.activeGroupId) { mutableStateOf(setOf<String>()) }
    var contextNode by remember { mutableStateOf<WorkspaceSidebarNode?>(null) }
    var folderSortTarget by remember(state.activeGroupId) { mutableStateOf<SettingsPathTarget?>(null) }
    var moveNodeTarget by remember { mutableStateOf<WorkspaceSidebarNode?>(null) }
    var deleteNodeTarget by remember { mutableStateOf<WorkspaceSidebarNode?>(null) }
    val pluginHostState by store.pluginHost.state.collectAsState()
    var expandedMountPaths by remember(state.activeGroupId) { mutableStateOf(setOf<String>()) }

    val activePath = state.destination.activeNotePath
    val activePluginPath = (state.destination as? WorkspaceDestination.PluginPath)?.logicalPath
    LaunchedEffect(activePath, state.sidebarTree) {
        if (activePath != null) {
            val ancestors = findAncestorIds(state.sidebarTree, activePath)
            if (ancestors.isNotEmpty()) {
                expandedIds = expandedIds + ancestors
            }
        }
    }

    val visibleRows = remember(
        state.sidebarTree,
        expandedIds,
        expandedCollapsedFolders,
        activePath,
        state.sharedPathSettings,
        state.localSettings,
        state.createdAtByPath,
        state.updatedAtByPath,
        state.activeGroupId,
        state.groupPresenceByPath,
        state.pathMetadata,
        state.index,
        state.roster,
    ) {
        flattenSidebarTree(
            nodes = state.sidebarTree,
            expandedIds = expandedIds,
            expandedCollapsedFolders = expandedCollapsedFolders,
            activePath = activePath,
            groupKey = state.activeGroupId ?: "local",
            sharedSettings = state.sharedPathSettings,
            localSettings = state.localSettings,
            createdAtByPath = state.createdAtByPath,
            updatedAtByPath = state.updatedAtByPath,
            index = state.index,
            sortContext = ItemSortContext(
                state.groupPresenceByPath,
                state.pathMetadata,
                propertyRegistry = state.index.propertyRegistry,
                roster = state.roster,
                resolvedPropertiesByPath = state.index.resolvedPropertiesByPath,
            ),
        )
    }

    val unseenKinds = remember(state.sidebarTree, state.unseenPaths, expandedIds) {
        WorkspaceSidebarTree.unseenKindByNodeId(
            nodes = state.sidebarTree,
            unseenPaths = state.unseenPaths,
            expandedNodeIds = expandedIds,
        )
    }

    val rootHomeUnseen = remember(state.unseenPaths) {
        WorkspacePath.ROOT_README.lowercase(Locale.ROOT) in state.unseenPaths
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding(),
    ) {
        GroupSwitcherHeader(
            state = state,
            onSwitchGroup = { groupId -> store.switchGroup(groupId) },
            onManageGroups = onManageGroups,
        )

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        LazyColumn(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            item(key = "nav-home") {
                SidebarDestinationRow(
                    label = "Home",
                    selected = state.destination is WorkspaceDestination.Home,
                    showUnseenDot = rootHomeUnseen,
                    leadingContent = {
                        Icon(
                            imageVector = Icons.Default.Home,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                    },
                    onClick = { onSelectDestination(WorkspaceDestination.Home) },
                    modifier = Modifier.testTag("sidebar-home"),
                )
            }

            if (state.viewSummaries.isNotEmpty()) {
                item(key = "section-views") {
                    SidebarSectionLabel(title = "Views")
                }

                items(
                    items = state.viewSummaries,
                    key = { "view-${it.id}" },
                ) { summary ->
                    val view = summary.view
                    val selected = activePath?.equals(view.id, ignoreCase = true) == true
                    val countBadge = if (view.showMatchingCount && summary.matchingCount > 0) {
                        summary.matchingCount.toString()
                    } else {
                        null
                    }
                    val showDot = summary.hasUnread ||
                        (view.viewAs == ViewPresentation.CONTACTS && state.hasUnseenContacts)

                    SidebarDestinationRow(
                        label = view.title,
                        selected = selected,
                        badgeText = countBadge,
                        showUnseenDot = showDot,
                        leadingContent = {
                            val emoji = view.emojiIcon
                            if (emoji != null) {
                                Text(text = emoji, style = MaterialTheme.typography.bodyMedium)
                            } else {
                                Icon(
                                    imageVector = when (view.viewAs) {
                                        ViewPresentation.TODOS -> Icons.Default.CheckCircle
                                        ViewPresentation.CALENDAR -> Icons.Default.CalendarMonth
                                        ViewPresentation.CONTACTS -> Icons.Default.Contacts
                                        ViewPresentation.NOTES, ViewPresentation.KANBAN -> Icons.Default.Description
                                    },
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        },
                        onClick = {
                            onSelectDestination(WorkspaceDestination.Note(view.id))
                        },
                        modifier = Modifier.testTag("sidebar-view-${view.id}"),
                    )
                }
            }

            if (pluginHostState.mountPoints.isNotEmpty()) {
                item(key = "section-mounts") {
                    SidebarSectionLabel(title = "Mounts")
                }

                for (mount in pluginHostState.mountPoints) {
                    val isSelected = activePluginPath?.equals(mount.logicalPath, ignoreCase = true) == true
                    val isExpanded = mount.logicalPath in expandedMountPaths
                    item(key = "mount-${mount.id}") {
                        SidebarDestinationRow(
                            label = mount.title.ifBlank { mount.logicalPath },
                            selected = isSelected,
                            badgeText = if (mount.available) null else "Off",
                            leadingContent = {
                                Icon(
                                    imageVector = if (mount.available) Icons.Default.Extension else Icons.Default.ExtensionOff,
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                )
                            },
                            onClick = {
                                if (mount.available) {
                                    if (isExpanded) {
                                        expandedMountPaths = expandedMountPaths - mount.logicalPath
                                    } else {
                                        expandedMountPaths = expandedMountPaths + mount.logicalPath
                                        store.pluginHost.loadVirtualChildrenIfNeeded(mount.logicalPath)
                                    }
                                }
                                onSelectDestination(WorkspaceDestination.PluginPath(mount.logicalPath))
                            },
                            modifier = Modifier.testTag("sidebar-mount-${mount.mountId}"),
                        )
                    }
                    if (mount.available && isExpanded) {
                        val children = pluginHostState.virtualChildrenByPath[mount.logicalPath].orEmpty()
                        items(
                            items = children,
                            key = { "vchild-${mount.mountId}-${it.logicalPath}" },
                        ) { child ->
                            val childSelected = activePluginPath?.equals(child.logicalPath, ignoreCase = true) == true
                            SidebarDestinationRow(
                                label = child.title,
                                selected = childSelected,
                                badgeText = child.badgeText,
                                leadingContent = {
                                    Icon(
                                        imageVector = if (child.isContainer) Icons.Default.Folder else Icons.Default.Description,
                                        contentDescription = null,
                                        modifier = Modifier.size(16.dp),
                                    )
                                },
                                onClick = {
                                    if (child.isContainer) {
                                        store.pluginHost.loadVirtualChildrenIfNeeded(child.logicalPath)
                                    }
                                    onSelectDestination(WorkspaceDestination.PluginPath(child.logicalPath))
                                },
                                modifier = Modifier
                                    .padding(start = 16.dp)
                                    .testTag("sidebar-vchild-${child.logicalPath}"),
                            )
                        }
                    }
                }
            }

            if (state.pinnedItems.isNotEmpty()) {
                item(key = "section-pinned") {
                    SidebarSectionLabel(title = "Pinned")
                }

                items(
                    items = state.pinnedItems,
                    key = { "pinned-${it.path}" },
                ) { entry ->
                    val selected = activePath?.equals(entry.path, ignoreCase = true) == true
                    val isUnseen = entry.path.lowercase(Locale.ROOT) in state.unseenPaths
                    SidebarDestinationRow(
                        label = entry.title,
                        selected = selected,
                        showUnseenDot = isUnseen,
                        leadingContent = {
                            if (entry.icon != null) {
                                Text(text = entry.icon!!, style = MaterialTheme.typography.bodyMedium)
                            } else {
                                Icon(
                                    imageVector = Icons.Default.PushPin,
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        },
                        onClick = {
                            onSelectDestination(WorkspaceDestination.Note(entry.path))
                        },
                        modifier = Modifier.testTag("sidebar-pinned-${entry.path}"),
                    )
                }
            }

            item(key = "section-notes") {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 10.dp, end = 2.dp, top = 12.dp, bottom = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "Notes",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = FontWeight.SemiBold,
                    )
                    IconButton(
                        onClick = { onCreateNote("") },
                        modifier = Modifier
                            .size(30.dp)
                            .testTag("sidebar-notes-add"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Add,
                            contentDescription = "New Note",
                            modifier = Modifier.size(18.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            if (visibleRows.isEmpty()) {
                item(key = "notes-empty") {
                    Text(
                        text = "No notes yet. Tap + to create one.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            } else {
                items(
                    items = visibleRows,
                    key = { it.key },
                ) { row ->
                    when (row) {
                        is VisibleSidebarRow.ShowMore -> {
                            TextButton(
                                onClick = { expandedCollapsedFolders = expandedCollapsedFolders + row.folderKey },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(start = (12 + row.depth * 14).dp)
                                    .testTag("sidebar-show-more-${row.folderKey}"),
                            ) {
                                Text(
                                    text = "Show ${row.hiddenCount} more",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }

                        is VisibleSidebarRow.Node -> {
                            val node = row.node
                            val selected = activePath?.equals(node.notePath, ignoreCase = true) == true
                            val hasChildren = !node.children.isNullOrEmpty()
                            val isExpanded = node.id in expandedIds
                            val unseenKind = unseenKinds[node.id] ?: SidebarUnseenKind.NONE

                            Box {
                                SidebarTreeRow(
                                    node = node,
                                    depth = row.depth,
                                    selected = selected,
                                    hasChildren = hasChildren,
                                    isExpanded = isExpanded,
                                    unseenKind = unseenKind,
                                    onToggleExpand = {
                                        expandedIds = if (isExpanded) {
                                            expandedIds - node.id
                                        } else {
                                            expandedIds + node.id
                                        }
                                    },
                                    onClick = {
                                        onSelectDestination(WorkspaceDestination.Note(node.notePath))
                                    },
                                    onOpenMenu = {
                                        contextNode = node
                                    },
                                )

                                if (contextNode?.id == node.id) {
                                    val isPinned = state.isPinned(node.notePath)
                                    val subtreeUnseen = remember(node, state.unseenPaths) {
                                        WorkspaceSidebarTree.unseenSubtreePaths(node, state.unseenPaths)
                                    }
                                    DropdownMenu(
                                        expanded = true,
                                        onDismissRequest = { contextNode = null },
                                    ) {
                                val actionTarget = LayeredSettingsResolver.target(node.notePath, node.title)
                                val groupId = state.activeGroupId
                                if (groupId != null && state.canMutateGroupSettings && onRunQuickAction != null) {
                                    for (action in PathQuickActions.resolve(
                                        actionTarget.scopePath, QuickActionSurface.SIDEBAR, groupId,
                                        state.localSettings, state.sharedPathSettings,
                                    )) {
                                        DropdownMenuItem(text = { Text(action.action.name) }, onClick = {
                                            contextNode = null
                                            onRunQuickAction(action)
                                        })
                                    }
                                }
                                if (groupId != null && state.canMutateGroupSettings && (node.isDirectory || hasChildren)) {
                                    DropdownMenuItem(text = { Text("Sort Folder…") }, onClick = {
                                        contextNode = null
                                        folderSortTarget = actionTarget
                                    })
                                }
                                if (onConfigureQuickActions != null) {
                                    DropdownMenuItem(text = { Text("Quick Action Settings") }, onClick = {
                                        contextNode = null
                                        onConfigureQuickActions(actionTarget)
                                    })
                                }
                                DropdownMenuItem(
                                    text = { Text("New Note Inside") },
                                    leadingIcon = { Icon(Icons.Default.Add, contentDescription = null) },
                                    onClick = {
                                        contextNode = null
                                        val dir = if (node.isDirectory) {
                                            node.childDirectory
                                        } else {
                                            WorkspacePath.companionDirectory(node.notePath)
                                        }
                                        expandedIds = expandedIds + node.id
                                        onCreateNote(dir)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(if (isPinned) "Unpin" else "Pin") },
                                    leadingIcon = { Icon(Icons.Default.PushPin, contentDescription = null) },
                                    onClick = {
                                        contextNode = null
                                        store.togglePin(node.notePath)
                                    },
                                )
                                if (subtreeUnseen.isNotEmpty()) {
                                    DropdownMenuItem(
                                        text = { Text("Mark as Seen") },
                                        leadingIcon = { Icon(Icons.Default.Check, contentDescription = null) },
                                        onClick = {
                                            contextNode = null
                                            store.markNotesSeen(subtreeUnseen)
                                        },
                                    )
                                }
                                if (node.notePath in state.notesMap) {
                                    DropdownMenuItem(
                                        text = { Text("Archive") },
                                        onClick = {
                                            contextNode = null
                                            store.setArchived(node.notePath, archived = true)
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text("Move to\u2026") },
                                    leadingIcon = { Icon(Icons.AutoMirrored.Filled.DriveFileMove, contentDescription = null) },
                                    onClick = {
                                        contextNode = null
                                        moveNodeTarget = node
                                    },
                                )
                                    DropdownMenuItem(
                                        text = { Text("Delete", color = MaterialTheme.colorScheme.error) },
                                        onClick = {
                                            contextNode = null
                                            deleteNodeTarget = node
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        ProfileFooterBar(
            state = state,
            onOpenSettings = onOpenSettings,
        )
    }

    folderSortTarget?.let { target ->
        val groupId = state.activeGroupId
        SortDialog(
            sort = LayeredSettingsResolver.resolveFolderSort(
                target.scopePath, groupId ?: "local", state.sharedPathSettings, state.localSettings,
            ),
            fields = io.f7z.spiti.ui.views.buildSortFields(state.index.allPropertyKeys, store.pluginHost.computedPropertyDescriptors),
            title = "Sort Folder",
            onApply = { sort ->
                store.updateFolderSort(target, sort, groupId)
                folderSortTarget = null
            },
            onDismiss = { folderSortTarget = null },
        )
    }

    val moveTarget = moveNodeTarget
    if (moveTarget != null) {
        val candidateDestinations = remember(state.sidebarTree, moveTarget) {
            collectMoveDestinations(state.sidebarTree, moveTarget)
        }
        AlertDialog(
            onDismissRequest = { moveNodeTarget = null },
            title = { Text("Move \"${moveTarget.title}\"") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (candidateDestinations.isEmpty()) {
                        Text(
                            text = "No other folder destinations are available.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        candidateDestinations.forEach { (label, dirPath) ->
                            TextButton(
                                onClick = {
                                    moveNodeTarget = null
                                    store.moveNode(moveTarget, dirPath)
                                },
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Icon(Icons.Default.Folder, contentDescription = null, modifier = Modifier.size(18.dp))
                                    Text(label)
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { moveNodeTarget = null }) {
                    Text("Cancel")
                }
            },
        )
    }

    val deleteTarget = deleteNodeTarget
    if (deleteTarget != null) {
        val pathsToDelete = remember(deleteTarget, state.notesMap) {
            collectPathsInSubtree(deleteTarget, state.notesMap.keys)
        }
        AlertDialog(
            onDismissRequest = { deleteNodeTarget = null },
            title = { Text("Delete \"${deleteTarget.title}\"?") },
            text = {
                val msg = if (pathsToDelete.size > 1) {
                    "This deletes ${pathsToDelete.size} notes for everyone in this household."
                } else {
                    "This deletes the note for everyone in this household."
                }
                Text(msg)
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        deleteNodeTarget = null
                        store.deleteNotes(pathsToDelete)
                    },
                ) {
                    Text("Delete", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { deleteNodeTarget = null }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun GroupSwitcherHeader(
    state: WorkspaceUiState,
    onSwitchGroup: (String) -> Unit,
    onManageGroups: () -> Unit,
) {
    var menuExpanded by remember { mutableStateOf(false) }

    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { menuExpanded = true }
                .padding(horizontal = 14.dp, vertical = 12.dp)
                .testTag("sidebar-group-switcher"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Surface(
                color = MaterialTheme.colorScheme.primaryContainer,
                shape = RoundedCornerShape(8.dp),
                modifier = Modifier.size(30.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.Default.Home,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = state.resolvedGroupTitle,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = state.syncStatus.label,
                    style = MaterialTheme.typography.labelSmall,
                    color = when (state.syncStatus) {
                        SyncStatus.APPROVAL_REQUIRED -> MaterialTheme.colorScheme.error
                        SyncStatus.SYNCED -> MaterialTheme.colorScheme.onSurfaceVariant
                        else -> MaterialTheme.colorScheme.primary
                    },
                )
            }
            Icon(
                imageVector = Icons.Default.UnfoldMore,
                contentDescription = "Switch group",
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
        }

        DropdownMenu(
            expanded = menuExpanded,
            onDismissRequest = { menuExpanded = false },
        ) {
            state.joinedGroups.forEach { entry ->
                val isCurrent = entry.id == state.activeGroupId
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(
                                text = entry.name.ifBlank { "Spiti+" },
                                fontWeight = if (isCurrent) FontWeight.SemiBold else FontWeight.Normal,
                            )
                            state.groupMemberCounts[entry.id]?.let { count ->
                                Text(
                                    text = if (count == 1) "1 member" else "$count members",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    style = MaterialTheme.typography.labelSmall,
                                )
                            }
                        }
                    },
                    trailingIcon = if (isCurrent) {
                        { Icon(Icons.Default.Check, contentDescription = null) }
                    } else {
                        null
                    },
                    onClick = {
                        menuExpanded = false
                        onSwitchGroup(entry.id)
                    },
                    modifier = Modifier.semantics { selected = isCurrent },
                )
            }
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text("Manage Groups\u2026") },
                leadingIcon = { Icon(Icons.Default.Settings, contentDescription = null) },
                onClick = {
                    menuExpanded = false
                    onManageGroups()
                },
            )
        }
    }
}

@Composable
private fun SidebarSectionLabel(title: String) {
    Text(
        text = title,
        style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(start = 10.dp, end = 10.dp, top = 12.dp, bottom = 4.dp),
    )
}

@Composable
private fun SidebarDestinationRow(
    label: String,
    selected: Boolean,
    leadingContent: @Composable () -> Unit,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    badgeText: String? = null,
    showUnseenDot: Boolean = false,
) {
    val bg = if (selected) {
        MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.65f)
    } else {
        Color.Transparent
    }
    val contentColor = if (selected) {
        MaterialTheme.colorScheme.onPrimaryContainer
    } else {
        MaterialTheme.colorScheme.onSurface
    }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(bg)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(Modifier.width(8.dp)) {
            if (showUnseenDot) UnseenDot(isDirect = true)
        }
        Box(
            modifier = Modifier.size(20.dp),
            contentAlignment = Alignment.Center,
        ) {
            leadingContent()
        }
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = contentColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (badgeText != null) {
            Text(
                text = badgeText,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@kotlin.OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SidebarTreeRow(
    node: WorkspaceSidebarNode,
    depth: Int,
    selected: Boolean,
    hasChildren: Boolean,
    isExpanded: Boolean,
    unseenKind: SidebarUnseenKind,
    onToggleExpand: () -> Unit,
    onClick: () -> Unit,
    onOpenMenu: () -> Unit,
) {
    val bg = if (selected) {
        MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.65f)
    } else {
        Color.Transparent
    }
    val tint = if (selected) {
        MaterialTheme.colorScheme.onPrimaryContainer
    } else {
        MaterialTheme.colorScheme.onSurface
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(bg)
            .combinedClickable(
                onClick = onClick,
                onLongClick = onOpenMenu,
            )
            .padding(start = (6 + depth * 14).dp, end = 4.dp, top = 6.dp, bottom = 6.dp)
            .testTag("sidebar-note-${node.notePath}"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (hasChildren) {
            IconButton(
                onClick = onToggleExpand,
                modifier = Modifier.size(24.dp),
            ) {
                Icon(
                    imageVector = if (isExpanded) Icons.Default.ExpandMore else Icons.Default.ChevronRight,
                    contentDescription = if (isExpanded) "Collapse ${node.title}" else "Expand ${node.title}",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp),
                )
            }
        } else {
            Spacer(modifier = Modifier.width(24.dp))
        }

        Box(Modifier.width(8.dp)) {
            if (unseenKind != SidebarUnseenKind.NONE) {
                UnseenDot(isDirect = unseenKind == SidebarUnseenKind.DIRECT)
            }
        }
        if (node.icon != null) {
            Text(text = node.icon!!, style = MaterialTheme.typography.bodyMedium)
        } else if (!node.isInsideChecklist) {
            Icon(
                imageVector = when (node.iconKind) {
                    WorkspaceSidebarIconKind.FOLDER -> Icons.Default.Folder
                    WorkspaceSidebarIconKind.CHECKLIST -> Icons.Default.CheckCircle
                    WorkspaceSidebarIconKind.PHOTO -> Icons.Default.Image
                    WorkspaceSidebarIconKind.DOCUMENT -> Icons.Default.Description
                },
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(17.dp),
            )
        }

        Text(
            text = node.title,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = tint,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )

        IconButton(
            onClick = onOpenMenu,
            modifier = Modifier.size(26.dp),
        ) {
            Icon(
                imageVector = Icons.Default.MoreHoriz,
                contentDescription = "Note options",
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(16.dp),
            )
        }
    }
}

@Composable
private fun UnseenDot(isDirect: Boolean) {
    val accent = MaterialTheme.colorScheme.primary
    Canvas(
        modifier = Modifier
            .size(8.dp)
            .semantics { stateDescription = if (isDirect) "Unread changes" else "Unread notes inside" },
    ) {
        if (isDirect) {
            drawCircle(color = accent)
        } else {
            drawCircle(color = accent, style = Stroke(width = 1.6.dp.toPx()))
        }
    }
}

@Composable
private fun ProfileFooterBar(
    state: WorkspaceUiState,
    onOpenSettings: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpenSettings)
            .padding(horizontal = 14.dp, vertical = 12.dp)
            .testTag("sidebar-settings-button"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        ProfileAvatar(
            avatarBytes = state.avatarBytes,
            name = state.resolvedDisplayName,
            size = 34.dp,
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = state.resolvedDisplayName,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = "Settings",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(
            imageVector = Icons.Default.Settings,
            contentDescription = "Settings",
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
    }
}

@Composable
fun ProfileAvatar(
    avatarBytes: ByteArray?,
    name: String,
    size: Dp = 36.dp,
) {
    val bitmap = remember(avatarBytes) {
        avatarBytes?.let { bytes ->
            runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }.getOrNull()
        }
    }
    if (bitmap != null) {
        Image(
            bitmap = bitmap,
            contentDescription = name,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .size(size)
                .clip(CircleShape),
        )
    } else {
        val initials = remember(name) {
            name.trim()
                .split(Regex("\\s+"))
                .filter { it.isNotEmpty() }
                .take(2)
                .joinToString("") { it.first().uppercaseChar().toString() }
                .ifEmpty { "?" }
        }
        Surface(
            color = MaterialTheme.colorScheme.secondaryContainer,
            shape = CircleShape,
            modifier = Modifier.size(size),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Text(
                    text = initials,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                )
            }
        }
    }
}

private const val SIDEBAR_SIBLING_COLLAPSE_THRESHOLD = 5

private fun flattenSidebarTree(
    nodes: List<WorkspaceSidebarNode>,
    expandedIds: Set<String>,
    expandedCollapsedFolders: Set<String>,
    activePath: String?,
    groupKey: String,
    sharedSettings: Map<String, io.f7z.spiti.domain.views.SettingsNode>,
    localSettings: io.f7z.spiti.domain.views.LocalSettingsDocument,
    createdAtByPath: Map<String, Long>,
    updatedAtByPath: Map<String, Long>,
    index: WorkspaceIndex,
    sortContext: ItemSortContext,
    nowMs: Long = System.currentTimeMillis(),
): List<VisibleSidebarRow> {
    val out = ArrayList<VisibleSidebarRow>()
    fun containsActive(node: WorkspaceSidebarNode): Boolean {
        if (activePath != null && node.notePath.equals(activePath, ignoreCase = true)) return true
        return node.children?.any(::containsActive) == true
    }

    fun visit(list: List<WorkspaceSidebarNode>, folderPath: String, depth: Int) {
        val sort = LayeredSettingsResolver.resolveFolderSort(folderPath, groupKey, sharedSettings, localSettings)
        val sorted = ItemSorter.sort(list, sort, sortContext.zone) { node ->
            val entry = index.entry(node.notePath)
            sortContext.forPath(
                title = node.title,
                path = node.notePath,
                createdAt = entry?.createdAt ?: createdAtByPath[node.notePath]?.takeIf { it > 0L }?.let(Instant::ofEpochMilli),
                updatedAtMs = entry?.updatedAtMs ?: updatedAtByPath[node.notePath] ?: 0L,
                properties = entry?.frontmatterProperties.orEmpty(),
            )
        }
        val collapseWindow = LayeredSettingsResolver.resolveFolderCollapseWindow(folderPath, groupKey, sharedSettings, localSettings)
        val windowMs = collapseWindow.millis
        val shouldCollapse = windowMs != null &&
            sorted.size > SIDEBAR_SIBLING_COLLAPSE_THRESHOLD &&
            folderPath !in expandedCollapsedFolders

        val visibleNodes: List<WorkspaceSidebarNode>
        val hiddenCount: Int
        if (!shouldCollapse) {
            visibleNodes = sorted
            hiddenCount = 0
        } else {
            val kept = ArrayList<WorkspaceSidebarNode>(sorted.size)
            var hidden = 0
            sorted.forEachIndexed { index, node ->
                val updatedAt = updatedAtByPath[node.notePath] ?: 0L
                val isRecent = updatedAt > 0L && (nowMs - updatedAt) <= windowMs!!
                val keep = index < SIDEBAR_SIBLING_COLLAPSE_THRESHOLD ||
                    isRecent ||
                    node.id in expandedIds ||
                    containsActive(node)
                if (keep) kept.add(node) else hidden++
            }
            visibleNodes = kept
            hiddenCount = hidden
        }

        for (node in visibleNodes) {
            out.add(VisibleSidebarRow.Node(node, depth))
            val children = node.children
            if (!children.isNullOrEmpty() && node.id in expandedIds) {
                val childFolder = node.childDirectory.trim('/').let { if (it.isEmpty()) "/" else "/$it" }
                visit(children, childFolder, depth + 1)
            }
        }
        if (hiddenCount > 0) {
            out.add(VisibleSidebarRow.ShowMore(folderPath, hiddenCount, depth))
        }
    }
    visit(nodes, "/", 0)
    return out
}

private fun findAncestorIds(
    nodes: List<WorkspaceSidebarNode>,
    targetNotePath: String,
): Set<String> {
    val result = mutableSetOf<String>()
    fun search(list: List<WorkspaceSidebarNode>, trail: List<String>): Boolean {
        for (node in list) {
            if (node.notePath.equals(targetNotePath, ignoreCase = true)) {
                result.addAll(trail)
                return true
            }
            val children = node.children
            if (!children.isNullOrEmpty()) {
                if (search(children, trail + node.id)) return true
            }
        }
        return false
    }
    search(nodes, emptyList())
    return result
}

private fun collectMoveDestinations(
    nodes: List<WorkspaceSidebarNode>,
    movingNode: WorkspaceSidebarNode,
): List<Pair<String, String>> {
    val out = mutableListOf<Pair<String, String>>()
    if (WorkspaceSidebarTree.canMove(movingNode, "")) {
        out.add("Workspace Root (/)" to "")
    }
    fun visit(list: List<WorkspaceSidebarNode>, prefixLabel: String) {
        for (candidate in list) {
            val dir = candidate.childDirectory.trim('/')
            if (dir.isNotEmpty() && WorkspaceSidebarTree.canMove(movingNode, dir)) {
                val label = if (prefixLabel.isEmpty()) candidate.title else "$prefixLabel / ${candidate.title}"
                out.add(label to dir)
            }
            candidate.children?.let { visit(it, candidate.title) }
        }
    }
    visit(nodes, "")
    return out
}

private fun collectPathsInSubtree(
    node: WorkspaceSidebarNode,
    allPaths: Set<String>,
): List<String> {
    val lowerSet = mutableSetOf<String>()
    val result = mutableListOf<String>()
    fun addIfPresent(p: String) {
        val lower = p.lowercase(Locale.ROOT)
        if (lowerSet.add(lower)) {
            allPaths.firstOrNull { it.equals(p, ignoreCase = true) }?.let { result.add(it) }
        }
    }
    addIfPresent(node.notePath)
    val prefix = node.childDirectory.trim('/')
    if (prefix.isNotEmpty()) {
        val dirPrefix = "$prefix/".lowercase(Locale.ROOT)
        for (path in allPaths) {
            if (path.lowercase(Locale.ROOT).startsWith(dirPrefix)) {
                addIfPresent(path)
            }
        }
    }
    return result
}
