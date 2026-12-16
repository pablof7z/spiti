package io.f7z.spiti.ui.agent

import android.text.format.DateUtils
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.ChatBubbleOutline
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PauseCircle
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.WifiOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.agent.AgentSessionStatus
import io.f7z.spiti.domain.agent.AgentSessionSummary
import io.f7z.spiti.state.AgentStore
import io.f7z.spiti.state.AgentUiState
import kotlinx.coroutines.launch
import java.util.Locale

private sealed interface LocalAgentRoute {
    data object NewSession : LocalAgentRoute
    data class Existing(val sessionId: String) : LocalAgentRoute
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AgentSessionsScreen(
    agentStore: AgentStore,
    groupName: String?,
    onOpenNote: (String) -> Unit,
    onOpenSettings: (() -> Unit)? = null,
    onOpenSession: ((sessionId: String?) -> Unit)? = null,
    autoRefresh: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val state by agentStore.uiState.collectAsState()
    val scope = rememberCoroutineScope()

    var localRouteKey by rememberSaveable(state.groupId) { mutableStateOf<String?>(null) }
    var renamingSession by remember { mutableStateOf<AgentSessionSummary?>(null) }
    var renameDraft by remember { mutableStateOf("") }

    val activeLocalRoute: LocalAgentRoute? = when (val key = localRouteKey) {
        null -> null
        "__new__" -> LocalAgentRoute.NewSession
        else -> LocalAgentRoute.Existing(key)
    }

    val openSessionRoute: (String?) -> Unit = { sessionId ->
        if (onOpenSession != null) {
            onOpenSession(sessionId)
        } else {
            localRouteKey = sessionId ?: "__new__"
        }
    }

    LaunchedEffect(state.groupId, state.isEnabled, autoRefresh) {
        if (autoRefresh && state.groupId != null && state.isEnabled && !state.isLocalFolderOnly) {
            agentStore.refreshSessions()
        }
    }

    if (onOpenSession == null && activeLocalRoute != null) {
        BackHandler {
            localRouteKey = null
        }
        AgentChatScreen(
            agentStore = agentStore,
            initialSessionId = (activeLocalRoute as? LocalAgentRoute.Existing)?.sessionId,
            onOpenNote = onOpenNote,
            onBack = { localRouteKey = null },
            modifier = modifier,
        )
        return
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        floatingActionButton = {
            if (state.isEnabled && !state.isLocalFolderOnly && state.sessions.isNotEmpty() && state.canStartSession) {
                ExtendedFloatingActionButton(
                    onClick = { openSessionRoute(null) },
                    icon = { Icon(Icons.Default.Add, contentDescription = null) },
                    text = { Text("New Session") },
                    modifier = Modifier.testTag("agent-new-session-button"),
                )
            }
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when {
                state.isLocalFolderOnly || state.groupId == null -> {
                    AgentCenteredStatusCard(
                        icon = Icons.Default.AutoAwesome,
                        title = "Household Agent Unavailable",
                        description = state.unavailabilityMessage
                            ?: "Join or create a household group to use the Agent.",
                        modifier = Modifier.testTag("agent-unavailable-state"),
                    )
                }

                !state.isEnabled -> {
                    AgentCenteredStatusCard(
                        icon = Icons.Default.AutoAwesome,
                        title = "Agent Disabled for This Group",
                        description = "Household Agent is turned off for ${groupName?.takeIf { it.isNotBlank() } ?: "this group"} on this device.",
                        primaryActionLabel = if (onOpenSettings != null) "Open Settings" else null,
                        primaryActionTag = "agent-open-settings-button",
                        onPrimaryAction = onOpenSettings,
                        modifier = Modifier.testTag("agent-disabled-state"),
                    )
                }

                state.unavailabilityMessage != null && state.sessions.isEmpty() -> {
                    AgentCenteredStatusCard(
                        icon = Icons.Default.ErrorOutline,
                        title = "Household Agent Unavailable",
                        description = state.unavailabilityMessage!!,
                        primaryActionLabel = "Try Again",
                        primaryActionTag = "agent-retry-button",
                        primaryEnabled = !state.isLoadingSessions,
                        onPrimaryAction = { scope.launch { agentStore.refreshSessions() } },
                        secondaryActionLabel = if (onOpenSettings != null) "Open Settings" else null,
                        secondaryActionTag = "agent-open-settings-button",
                        onSecondaryAction = onOpenSettings,
                        modifier = Modifier.testTag("agent-unavailable-state"),
                    )
                }

                state.sessions.isEmpty() && state.isLoadingSessions -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(24.dp)
                            .testTag("agent-loading-state"),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        CircularProgressIndicator()
                        Spacer(Modifier.height(12.dp))
                        Text(
                            text = "Checking Agent\u2026",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }

                state.sessions.isEmpty() -> {
                    Column(modifier = Modifier.fillMaxSize()) {
                        AgentSessionsStatusBanner(state = state)
                        AgentCenteredStatusCard(
                            icon = Icons.Default.AutoAwesome,
                            title = "No Agent Sessions Yet",
                            description = "Delegate household research or ask the agent to update notes in ${groupName?.takeIf { it.isNotBlank() } ?: "this workspace"}.",
                            primaryActionLabel = "New Session",
                            primaryActionTag = "agent-empty-new-session",
                            primaryEnabled = state.canStartSession,
                            onPrimaryAction = { openSessionRoute(null) },
                            secondaryActionLabel = "Refresh",
                            secondaryActionTag = "agent-refresh-button",
                            onSecondaryAction = { scope.launch { agentStore.refreshSessions() } },
                            modifier = Modifier
                                .weight(1f)
                                .testTag("agent-empty-state"),
                        )
                    }
                }

                else -> {
                    PullToRefreshBox(
                        isRefreshing = state.isLoadingSessions,
                        onRefresh = { scope.launch { agentStore.refreshSessions() } },
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .testTag("agent-sessions-list"),
                            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 88.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            item(key = "sessions-header") {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = groupName?.takeIf { it.isNotBlank() } ?: "Household",
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            text = state.statusText,
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                        IconButton(
                                            onClick = { scope.launch { agentStore.refreshSessions() } },
                                            enabled = !state.isLoadingSessions,
                                            modifier = Modifier.testTag("agent-refresh-button"),
                                        ) {
                                            Icon(Icons.Default.Refresh, contentDescription = "Refresh sessions")
                                        }
                                        if (onOpenSettings != null) {
                                            IconButton(
                                                onClick = onOpenSettings,
                                                modifier = Modifier.testTag("agent-open-settings-button"),
                                            ) {
                                                Icon(Icons.Default.Settings, contentDescription = "Agent settings")
                                            }
                                        }
                                    }
                                }
                            }

                            if (state.isPaused || state.unavailabilityMessage != null || state.isOffline) {
                                item(key = "sessions-banner") {
                                    AgentSessionsStatusBanner(state = state)
                                }
                            }

                            items(items = state.sessions, key = { it.id }) { session ->
                                val isStreaming = session.id in state.streamingSessionIds ||
                                    session.status == AgentSessionStatus.RUNNING
                                AgentSessionCard(
                                    session = session,
                                    isStreaming = isStreaming,
                                    onClick = { openSessionRoute(session.id) },
                                    onRenameClick = {
                                        renamingSession = session
                                        renameDraft = session.title
                                    },
                                    onDeleteClick = {
                                        scope.launch { agentStore.delete(session.id) }
                                    },
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    val renameTarget = renamingSession
    if (renameTarget != null) {
        val trimmedDraft = renameDraft.trim()
        AlertDialog(
            onDismissRequest = { renamingSession = null },
            title = { Text("Rename Session") },
            text = {
                OutlinedTextField(
                    value = renameDraft,
                    onValueChange = { renameDraft = it },
                    label = { Text("Session title") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("agent-rename-input"),
                )
            },
            confirmButton = {
                TextButton(
                    enabled = trimmedDraft.isNotEmpty(),
                    onClick = {
                        renamingSession = null
                        scope.launch { agentStore.rename(renameTarget.id, trimmedDraft) }
                    },
                    modifier = Modifier.testTag("agent-rename-save"),
                ) {
                    Text("Save")
                }
            },
            dismissButton = {
                TextButton(onClick = { renamingSession = null }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun AgentSessionsStatusBanner(state: AgentUiState) {
    when {
        state.isPaused -> {
            AgentStatusBannerSurface(
                icon = Icons.Default.PauseCircle,
                text = "Agent is paused. Ask an operator to resume it before sending new messages.",
                containerColor = MaterialTheme.colorScheme.tertiaryContainer,
                contentColor = MaterialTheme.colorScheme.onTertiaryContainer,
                modifier = Modifier.testTag("agent-paused-banner"),
            )
        }
        state.unavailabilityMessage != null -> {
            AgentStatusBannerSurface(
                icon = Icons.Default.ErrorOutline,
                text = state.unavailabilityMessage,
                containerColor = MaterialTheme.colorScheme.errorContainer,
                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                modifier = Modifier.testTag("agent-unavailable-banner"),
            )
        }
        state.isOffline -> {
            AgentStatusBannerSurface(
                icon = Icons.Default.WifiOff,
                text = "Offline \u2014 showing saved sessions. Pull to refresh when reconnected.",
                containerColor = MaterialTheme.colorScheme.secondaryContainer,
                contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                modifier = Modifier.testTag("agent-offline-banner"),
            )
        }
    }
}

@Composable
internal fun AgentStatusBannerSurface(
    icon: ImageVector,
    text: String,
    containerColor: Color,
    contentColor: Color,
    modifier: Modifier = Modifier,
) {
    Surface(
        color = containerColor,
        contentColor = contentColor,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(imageVector = icon, contentDescription = null, modifier = Modifier.size(18.dp))
            Text(
                text = text,
                style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.weight(1f),
            )
        }
    }
}

@Composable
private fun AgentSessionCard(
    session: AgentSessionSummary,
    isStreaming: Boolean,
    onClick: () -> Unit,
    onRenameClick: () -> Unit,
    onDeleteClick: () -> Unit,
) {
    var menuExpanded by remember { mutableStateOf(false) }

    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("agent-session-row-${session.id}"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp, end = 6.dp, top = 12.dp, bottom = 12.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Surface(
                shape = CircleShape,
                color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.7f),
                modifier = Modifier.size(38.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.Default.AutoAwesome,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(19.dp),
                    )
                }
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Text(
                    text = session.title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )

                val preview = session.lastMessagePreview?.trim().orEmpty()
                if (preview.isNotEmpty()) {
                    Text(
                        text = preview,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    AgentSessionStatusPill(
                        session = session,
                        isStreaming = isStreaming,
                    )
                    AgentChannelBadges(session = session)
                }
            }

            Box {
                IconButton(
                    onClick = { menuExpanded = true },
                    modifier = Modifier.testTag("agent-session-menu-${session.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Default.MoreVert,
                        contentDescription = "Session options",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = { menuExpanded = false },
                ) {
                    DropdownMenuItem(
                        text = { Text("Rename") },
                        leadingIcon = { Icon(Icons.Default.Edit, contentDescription = null) },
                        onClick = {
                            menuExpanded = false
                            onRenameClick()
                        },
                        modifier = Modifier.testTag("agent-session-rename-${session.id}"),
                    )
                    DropdownMenuItem(
                        text = { Text("Delete", color = MaterialTheme.colorScheme.error) },
                        leadingIcon = {
                            Icon(
                                Icons.Default.Delete,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.error,
                            )
                        },
                        onClick = {
                            menuExpanded = false
                            onDeleteClick()
                        },
                        modifier = Modifier.testTag("agent-session-delete-${session.id}"),
                    )
                }
            }
        }
    }
}

@Composable
private fun AgentSessionStatusPill(
    session: AgentSessionSummary,
    isStreaming: Boolean,
) {
    val relativeTime = remember(session.updatedAtMs) {
        formatRelativeTime(session.updatedAtMs)
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier.testTag("agent-session-status-${session.id}"),
    ) {
        when {
            isStreaming -> {
                CircularProgressIndicator(
                    modifier = Modifier.size(12.dp),
                    strokeWidth = 2.dp,
                )
                Text(
                    text = "Running",
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                )
            }
            session.status == AgentSessionStatus.ERROR -> {
                Surface(
                    shape = RoundedCornerShape(6.dp),
                    color = MaterialTheme.colorScheme.errorContainer,
                ) {
                    Text(
                        text = "Error",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
                Text(
                    text = relativeTime,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            else -> {
                Surface(
                    shape = RoundedCornerShape(6.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                ) {
                    Text(
                        text = "Idle",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
                Text(
                    text = relativeTime,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun AgentChannelBadges(session: AgentSessionSummary) {
    val channelsLower = remember(session.sourceChannels) {
        session.sourceChannels.map { it.lowercase(Locale.ROOT) }.toSet()
    }
    val hasTelegram = "telegram" in channelsLower
    val hasApp = "app" in channelsLower || channelsLower.isEmpty()

    Row(
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.testTag("agent-session-channel-${session.id}"),
    ) {
        if (hasTelegram) {
            Surface(
                shape = RoundedCornerShape(6.dp),
                color = MaterialTheme.colorScheme.secondaryContainer,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.Send,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSecondaryContainer,
                        modifier = Modifier.size(11.dp),
                    )
                    Text(
                        text = "Telegram",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                    )
                }
            }
        }
        if (hasApp) {
            Surface(
                shape = RoundedCornerShape(6.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.ChatBubbleOutline,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(11.dp),
                    )
                    Text(
                        text = "App",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
private fun AgentCenteredStatusCard(
    icon: ImageVector,
    title: String,
    description: String,
    modifier: Modifier = Modifier,
    primaryActionLabel: String? = null,
    primaryActionTag: String? = null,
    primaryEnabled: Boolean = true,
    onPrimaryAction: (() -> Unit)? = null,
    secondaryActionLabel: String? = null,
    secondaryActionTag: String? = null,
    onSecondaryAction: (() -> Unit)? = null,
) {
    Box(
        modifier = modifier
            .fillMaxSize()
            .padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 420.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Surface(
                shape = CircleShape,
                color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.6f),
                modifier = Modifier.size(56.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(28.dp),
                    )
                }
            }
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
            )
            Text(
                text = description,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            if (primaryActionLabel != null && onPrimaryAction != null) {
                Spacer(Modifier.height(4.dp))
                Button(
                    onClick = onPrimaryAction,
                    enabled = primaryEnabled,
                    modifier = if (primaryActionTag != null) Modifier.testTag(primaryActionTag) else Modifier,
                ) {
                    Text(primaryActionLabel)
                }
            }
            if (secondaryActionLabel != null && onSecondaryAction != null) {
                OutlinedButton(
                    onClick = onSecondaryAction,
                    modifier = if (secondaryActionTag != null) Modifier.testTag(secondaryActionTag) else Modifier,
                ) {
                    Text(secondaryActionLabel)
                }
            }
        }
    }
}

private fun formatRelativeTime(timestampMs: Long): String {
    val now = System.currentTimeMillis()
    if (now - timestampMs < DateUtils.MINUTE_IN_MILLIS) {
        return "Just now"
    }
    return DateUtils.getRelativeTimeSpanString(
        timestampMs,
        now,
        DateUtils.MINUTE_IN_MILLIS,
        DateUtils.FORMAT_ABBREV_RELATIVE,
    ).toString()
}
