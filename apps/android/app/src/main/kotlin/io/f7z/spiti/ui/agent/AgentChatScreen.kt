package io.f7z.spiti.ui.agent

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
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
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.PauseCircle
import androidx.compose.material.icons.filled.StopCircle
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material.icons.filled.WifiOff
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.agent.AgentActivityItem
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.agent.AgentSessionStatus
import io.f7z.spiti.domain.agent.AgentTranscriptItem
import io.f7z.spiti.domain.agent.AgentTurnStatus
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.AgentPreferenceKeys
import io.f7z.spiti.state.AgentStore
import kotlinx.coroutines.launch
import uniffi.notes_peer.LocalNotes
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

@Composable
fun AgentChatScreen(
    agentStore: AgentStore,
    initialSessionId: String?,
    onOpenNote: (String) -> Unit,
    onBack: (() -> Unit)? = null,
    autoLoad: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val state by agentStore.uiState.collectAsState()
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()

    var sessionId by rememberSaveable(initialSessionId) { mutableStateOf(initialSessionId) }
    var draftText by rememberSaveable(initialSessionId) { mutableStateOf("") }

    val currentSession = remember(sessionId, state.sessions) {
        sessionId?.let { id -> state.sessions.firstOrNull { it.id == id } }
    }
    val messages = remember(sessionId, state.transcripts) {
        sessionId?.let { id -> state.transcripts[id] }.orEmpty()
    }
    val isStreaming = remember(sessionId, state.streamingSessionIds, currentSession) {
        sessionId != null && (
            sessionId in state.streamingSessionIds ||
                currentSession?.status == AgentSessionStatus.RUNNING
            )
    }

    val canSend = draftText.trim().isNotEmpty() &&
        !state.isPaused &&
        !state.isLocalFolderOnly &&
        state.isEnabled

    LaunchedEffect(sessionId, autoLoad) {
        val activeId = sessionId
        if (autoLoad && activeId != null && state.isEnabled) {
            agentStore.openSession(activeId)
        }
    }

    LaunchedEffect(messages.size, messages.lastOrNull()?.text?.length) {
        if (messages.isNotEmpty()) {
            listState.animateScrollToItem(messages.lastIndex)
        }
    }

    fun sendDraft() {
        val pending = draftText.trim()
        if (pending.isEmpty() || !canSend) return
        draftText = ""
        scope.launch {
            val previousError = agentStore.uiState.value.sendErrorMessage
            val resolvedId = agentStore.sendPrompt(pending, sessionId)
            if (resolvedId != null) {
                sessionId = resolvedId
            }
            val nextError = agentStore.uiState.value.sendErrorMessage
            if (nextError != null && nextError != previousError) {
                draftText = pending
            }
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding(),
    ) {
        if (onBack != null || currentSession != null) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (onBack != null) {
                        IconButton(
                            onClick = onBack,
                            modifier = Modifier.testTag("agent-chat-back"),
                        ) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to sessions")
                        }
                    } else {
                        Spacer(Modifier.width(8.dp))
                    }
                    Text(
                        text = currentSession?.title ?: "New Session",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier
                            .weight(1f)
                            .testTag("agent-chat-title"),
                    )
                    if (isStreaming) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.padding(end = 8.dp),
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(14.dp),
                                strokeWidth = 2.dp,
                            )
                            Text(
                                text = "Streaming",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    }
                }
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        }

        if (state.isPaused) {
            AgentStatusBannerSurface(
                icon = Icons.Default.PauseCircle,
                text = "Agent is paused. Ask an operator to resume it.",
                containerColor = MaterialTheme.colorScheme.tertiaryContainer,
                contentColor = MaterialTheme.colorScheme.onTertiaryContainer,
                modifier = Modifier
                    .padding(horizontal = 12.dp, vertical = 6.dp)
                    .testTag("agent-chat-paused-banner"),
            )
        } else if (state.isOffline) {
            AgentStatusBannerSurface(
                icon = Icons.Default.WifiOff,
                text = "Offline \u2014 reconnect to send messages.",
                containerColor = MaterialTheme.colorScheme.secondaryContainer,
                contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                modifier = Modifier
                    .padding(horizontal = 12.dp, vertical = 6.dp)
                    .testTag("agent-chat-offline-banner"),
            )
        }

        val sendError = state.sendErrorMessage
        if (!sendError.isNullOrBlank()) {
            Surface(
                color = MaterialTheme.colorScheme.errorContainer,
                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 6.dp)
                    .testTag("agent-send-error-banner"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(Icons.Default.Warning, contentDescription = null, modifier = Modifier.size(18.dp))
                    Text(
                        text = sendError,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(
                        onClick = { agentStore.clearSendError() },
                        modifier = Modifier.size(28.dp),
                    ) {
                        Icon(Icons.Default.Close, contentDescription = "Dismiss", modifier = Modifier.size(16.dp))
                    }
                }
            }
        }

        LazyColumn(
            state = listState,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .testTag("agent-chat-messages"),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (messages.isEmpty()) {
                item(key = "empty-chat") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 40.dp, start = 16.dp, end = 16.dp)
                            .testTag("agent-chat-empty"),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Surface(
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.6f),
                            modifier = Modifier.size(54.dp),
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    imageVector = Icons.Default.AutoAwesome,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(26.dp),
                                )
                            }
                        }
                        Text(
                            text = "Start a Household Agent Session",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            textAlign = TextAlign.Center,
                        )
                        Text(
                            text = "Ask it to research options, summarize notes, or update unlocked Spiti+ documents live.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            } else {
                items(items = messages, key = { it.id }) { item ->
                    AgentMessageBubble(
                        item = item,
                        onOpenNote = onOpenNote,
                    )
                }
            }
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = draftText,
                    onValueChange = { draftText = it },
                    placeholder = { Text("Ask the household agent\u2026") },
                    enabled = !state.isPaused && !state.isLocalFolderOnly && state.isEnabled,
                    maxLines = 5,
                    shape = RoundedCornerShape(20.dp),
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        imeAction = ImeAction.Send,
                    ),
                    keyboardActions = KeyboardActions(
                        onSend = {
                            if (canSend && !isStreaming) sendDraft()
                        },
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .testTag("agent-composer-field"),
                )

                val activeId = sessionId
                if (isStreaming && activeId != null) {
                    IconButton(
                        onClick = { scope.launch { agentStore.stop(activeId) } },
                        modifier = Modifier
                            .size(48.dp)
                            .testTag("agent-stop-button"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.StopCircle,
                            contentDescription = "Stop agent",
                            tint = MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(32.dp),
                        )
                    }
                } else {
                    IconButton(
                        onClick = { sendDraft() },
                        enabled = canSend,
                        modifier = Modifier
                            .size(48.dp)
                            .testTag("agent-send-button"),
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.Send,
                            contentDescription = "Send message",
                            tint = if (canSend) {
                                MaterialTheme.colorScheme.primary
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.4f)
                            },
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AgentMessageBubble(
    item: AgentTranscriptItem,
    onOpenNote: (String) -> Unit,
) {
    val isUser = item.role == AgentTranscriptItem.Role.USER
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("agent-message-${item.id}"),
        horizontalAlignment = if (isUser) Alignment.End else Alignment.Start,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (!isUser && item.activities.isNotEmpty()) {
            Column(
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                item.activities.forEach { activity ->
                    AgentActivityRow(
                        activity = activity,
                        onOpenNote = onOpenNote,
                    )
                }
            }
        }

        if (item.text.isNotEmpty() || item.status == AgentTurnStatus.STREAMING) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = if (isUser) Arrangement.End else Arrangement.Start,
            ) {
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = if (isUser) {
                        MaterialTheme.colorScheme.primary
                    } else {
                        MaterialTheme.colorScheme.surfaceContainerLow
                    },
                    border = if (isUser) {
                        null
                    } else {
                        BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
                    },
                    modifier = Modifier.widthIn(max = 560.dp),
                ) {
                    Box(modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
                        when {
                            item.text.isEmpty() && item.status == AgentTurnStatus.STREAMING -> {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(16.dp),
                                        strokeWidth = 2.dp,
                                    )
                                    Text(
                                        text = "Thinking\u2026",
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            isUser -> {
                                SelectionContainer {
                                    Text(
                                        text = item.text,
                                        style = MaterialTheme.typography.bodyLarge,
                                        color = MaterialTheme.colorScheme.onPrimary,
                                    )
                                }
                            }
                            else -> {
                                SelectionContainer {
                                    AgentMarkdownContent(
                                        markdown = item.text,
                                        onOpenNote = onOpenNote,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        if (!isUser && item.editedPaths.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                item.editedPaths.forEach { path ->
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .clickable { onOpenNote(path) }
                            .testTag("agent-note-chip-$path"),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Default.Description,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(16.dp),
                            )
                            Text(
                                text = "Open ${WorkspacePath.displayName(path)}",
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        }
                    }
                }
            }
        }

        if (item.status == AgentTurnStatus.STOPPED) {
            Text(
                text = "Stopped",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun AgentActivityRow(
    activity: AgentActivityItem,
    onOpenNote: (String) -> Unit,
) {
    val notePath = activity.notePath
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .let { mod ->
                if (!notePath.isNullOrBlank()) mod.clickable { onOpenNote(notePath) } else mod
            }
            .testTag("agent-activity-${activity.id}"),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            when (activity.state) {
                AgentActivityItem.State.RUNNING -> {
                    CircularProgressIndicator(
                        modifier = Modifier.size(12.dp),
                        strokeWidth = 2.dp,
                    )
                }
                AgentActivityItem.State.ERROR -> {
                    Icon(
                        imageVector = Icons.Default.ErrorOutline,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.error,
                        modifier = Modifier.size(14.dp),
                    )
                }
                AgentActivityItem.State.DONE -> {
                    Icon(
                        imageVector = Icons.Default.CheckCircle,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(14.dp),
                    )
                }
            }
            Text(
                text = activity.label,
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * Group Advanced -> Agent settings section for toggling Household Agent per group
 * (`spiti-agent-disabled-<group_uuid_lower>`) and configuring a custom endpoint URL
 * (`spiti-agent-endpoint-<group_uuid_lower>`).
 */
@Composable
fun AgentGroupSettingsSection(
    agentStore: AgentStore,
    groupId: String,
    peer: LocalNotes? = null,
    autoCheckOnAppear: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val state by agentStore.uiState.collectAsState()
    val scope = rememberCoroutineScope()
    val normalizedGroupId = remember(groupId) { AgentPreferenceKeys.normalizeGroupId(groupId) }
    val isActiveGroup = state.groupId == normalizedGroupId

    var persistedEnabled by remember(normalizedGroupId) { mutableStateOf(true) }
    var persistedEndpoint by remember(normalizedGroupId) { mutableStateOf(AgentAuthSigning.DEFAULT_BASE_URL) }
    var draftEndpoint by remember(normalizedGroupId) { mutableStateOf(AgentAuthSigning.DEFAULT_BASE_URL) }
    var endpointError by remember(normalizedGroupId) { mutableStateOf<String?>(null) }

    LaunchedEffect(normalizedGroupId, state.groupId, state.isEnabled, state.endpointUrl) {
        val enabled = if (isActiveGroup) state.isEnabled else agentStore.isEnabledForGroup(normalizedGroupId)
        val endpoint = if (isActiveGroup) state.endpointUrl else agentStore.endpointForGroup(normalizedGroupId)
        persistedEnabled = enabled
        persistedEndpoint = endpoint
        draftEndpoint = endpoint
        endpointError = null
    }

    LaunchedEffect(normalizedGroupId, persistedEnabled, persistedEndpoint, autoCheckOnAppear) {
        if (autoCheckOnAppear && isActiveGroup && persistedEnabled) {
            agentStore.refreshSessions()
        }
    }

    fun saveEndpoint(raw: String) {
        if (!AgentPreferenceKeys.isValidEndpointInput(raw)) {
            endpointError = "Enter a valid http:// or https:// URL."
            return
        }
        endpointError = null
        scope.launch {
            val saved = agentStore.updateEndpoint(raw, normalizedGroupId, peer)
            if (saved) {
                val resolved = agentStore.endpointForGroup(normalizedGroupId)
                persistedEndpoint = resolved
                draftEndpoint = resolved
                if (isActiveGroup && persistedEnabled) {
                    agentStore.refreshSessions()
                }
            } else {
                endpointError = "Enter a valid http:// or https:// URL."
            }
        }
    }

    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        shape = RoundedCornerShape(14.dp),
        modifier = modifier
            .fillMaxWidth()
            .testTag("group-agent-section"),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(
                    imageVector = Icons.Default.AutoAwesome,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Enable Agent",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        text = "Show Agent in the sidebar for this group on this device.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(
                    checked = persistedEnabled,
                    onCheckedChange = { enabled ->
                        persistedEnabled = enabled
                        scope.launch {
                            agentStore.setEnabled(enabled, normalizedGroupId)
                            if (enabled && isActiveGroup) {
                                agentStore.refreshSessions()
                            }
                        }
                    },
                    modifier = Modifier.testTag("group-agent-enabled"),
                )
            }

            if (persistedEnabled) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Status",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        text = if (isActiveGroup) state.statusText else "Enabled",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.testTag("group-agent-status"),
                    )
                }

                OutlinedTextField(
                    value = draftEndpoint,
                    onValueChange = {
                        draftEndpoint = it
                        endpointError = null
                    },
                    label = { Text("Agent endpoint URL") },
                    placeholder = { Text(AgentAuthSigning.DEFAULT_BASE_URL) },
                    singleLine = true,
                    isError = endpointError != null,
                    supportingText = endpointError?.let { err -> { Text(err) } },
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Uri,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(
                        onDone = { saveEndpoint(draftEndpoint) },
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("group-agent-endpoint-field"),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                ) {
                    if (persistedEndpoint != AgentAuthSigning.DEFAULT_BASE_URL ||
                        draftEndpoint.trim() != AgentAuthSigning.DEFAULT_BASE_URL
                    ) {
                        OutlinedButton(
                            onClick = { saveEndpoint("") },
                            modifier = Modifier.testTag("group-agent-endpoint-reset"),
                        ) {
                            Text("Reset Default")
                        }
                    }
                    Button(
                        enabled = draftEndpoint.trim() != persistedEndpoint,
                        onClick = { saveEndpoint(draftEndpoint) },
                        modifier = Modifier.testTag("group-agent-endpoint-save"),
                    ) {
                        Text("Save Endpoint")
                    }
                }

                val unavailable = if (isActiveGroup) state.unavailabilityMessage else null
                if (!unavailable.isNullOrBlank() && !state.isLoadingSessions) {
                    Text(
                        text = unavailable,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    OutlinedButton(
                        onClick = { scope.launch { agentStore.refreshSessions() } },
                        modifier = Modifier.testTag("group-agent-retry-button"),
                    ) {
                        Text("Try Again")
                    }
                }
            }
        }
    }
}

internal sealed interface AgentMarkdownBlock {
    data class Heading(val level: Int, val text: String) : AgentMarkdownBlock
    data class BulletItem(val indent: Int, val text: String) : AgentMarkdownBlock
    data class NumberedItem(val indent: Int, val number: String, val text: String) : AgentMarkdownBlock
    data class Blockquote(val text: String) : AgentMarkdownBlock
    data class CodeBlock(val language: String?, val code: String) : AgentMarkdownBlock
    data object Divider : AgentMarkdownBlock
    data class Paragraph(val text: String) : AgentMarkdownBlock

    companion object {
        fun parse(source: String): List<AgentMarkdownBlock> {
            val lines = source.replace("\r\n", "\n").split('\n')
            val blocks = mutableListOf<AgentMarkdownBlock>()
            val paragraphLines = mutableListOf<String>()
            var inCodeBlock = false
            var codeLanguage: String? = null
            val codeLines = mutableListOf<String>()

            fun flushParagraph() {
                if (paragraphLines.isEmpty()) return
                val joined = paragraphLines.joinToString("\n").trim()
                paragraphLines.clear()
                if (joined.isNotEmpty()) {
                    blocks.add(Paragraph(joined))
                }
            }

            for (line in lines) {
                val trimmed = line.trim()
                if (trimmed.startsWith("```")) {
                    if (inCodeBlock) {
                        blocks.add(CodeBlock(codeLanguage, codeLines.joinToString("\n")))
                        codeLines.clear()
                        codeLanguage = null
                        inCodeBlock = false
                    } else {
                        flushParagraph()
                        codeLanguage = trimmed.drop(3).trim().takeIf { it.isNotEmpty() }
                        inCodeBlock = true
                    }
                    continue
                }
                if (inCodeBlock) {
                    codeLines.add(line)
                    continue
                }
                if (trimmed.isEmpty()) {
                    flushParagraph()
                    continue
                }
                if (isHorizontalRule(trimmed)) {
                    flushParagraph()
                    blocks.add(Divider)
                    continue
                }
                val heading = parseHeading(trimmed)
                if (heading != null) {
                    flushParagraph()
                    blocks.add(Heading(heading.first, heading.second))
                    continue
                }
                if (trimmed.startsWith(">")) {
                    flushParagraph()
                    blocks.add(Blockquote(trimmed.drop(1).trim()))
                    continue
                }
                val bullet = parseBullet(line)
                if (bullet != null) {
                    flushParagraph()
                    blocks.add(BulletItem(bullet.first, bullet.second))
                    continue
                }
                val numbered = parseNumbered(line)
                if (numbered != null) {
                    flushParagraph()
                    blocks.add(NumberedItem(numbered.first, numbered.second, numbered.third))
                    continue
                }
                paragraphLines.add(line)
            }

            if (inCodeBlock) {
                blocks.add(CodeBlock(codeLanguage, codeLines.joinToString("\n")))
            } else {
                flushParagraph()
            }
            return blocks
        }

        private fun isHorizontalRule(trimmed: String): Boolean {
            if (trimmed.length < 3) return false
            val first = trimmed.first()
            if (first != '-' && first != '*' && first != '_') return false
            return trimmed.all { it == first || it == ' ' }
        }

        private fun parseHeading(trimmed: String): Pair<Int, String>? {
            var level = 0
            while (level < trimmed.length && level < 6 && trimmed[level] == '#') level++
            if (level !in 1..6) return null
            if (level >= trimmed.length || trimmed[level] != ' ') return null
            val text = trimmed.substring(level + 1).trim()
            return if (text.isEmpty()) null else level to text
        }

        private fun leadingIndent(line: String): Pair<Int, String> {
            var spaces = 0
            var idx = 0
            while (idx < line.length) {
                when (line[idx]) {
                    ' ' -> spaces += 1
                    '\t' -> spaces += 2
                    else -> break
                }
                idx++
            }
            return (spaces / 2) to line.substring(idx)
        }

        private fun parseBullet(line: String): Pair<Int, String>? {
            val (indent, rest) = leadingIndent(line)
            if (rest.length < 2) return null
            val marker = rest[0]
            if ((marker == '-' || marker == '*' || marker == '+') && rest[1] == ' ') {
                return indent to rest.substring(2)
            }
            return null
        }

        private fun parseNumbered(line: String): Triple<Int, String, String>? {
            val (indent, rest) = leadingIndent(line)
            var idx = 0
            while (idx < rest.length && rest[idx].isDigit()) idx++
            if (idx == 0 || idx + 1 >= rest.length) return null
            if (rest[idx] != '.' || rest[idx + 1] != ' ') return null
            return Triple(indent, rest.substring(0, idx), rest.substring(idx + 2))
        }

        internal fun resolveNoteTarget(rawTarget: String): String? {
            val trimmed = rawTarget.trim()
            if (trimmed.startsWith("spiti-note://", ignoreCase = true)) {
                val withoutScheme = trimmed.substringAfter("spiti-note://")
                val pathPart = withoutScheme.substringAfter('/').trimStart('/')
                if (pathPart.isEmpty()) return null
                return runCatching {
                    URLDecoder.decode(pathPart.replace("+", "%2B"), StandardCharsets.UTF_8.name())
                }.getOrDefault(pathPart)
            }
            if (!trimmed.contains("://") && trimmed.lowercase().endsWith(".md")) {
                return trimmed.trimStart('/')
            }
            return null
        }
    }
}

@Composable
private fun AgentMarkdownContent(
    markdown: String,
    onOpenNote: (String) -> Unit,
) {
    val blocks = remember(markdown) { AgentMarkdownBlock.parse(markdown) }
    val uriHandler = LocalUriHandler.current

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEachIndexed { index, block ->
            when (block) {
                is AgentMarkdownBlock.Heading -> {
                    val style = when (block.level) {
                        1 -> MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.Bold)
                        2 -> MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.Bold)
                        else -> MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold)
                    }
                    Text(
                        text = buildAgentInlineMarkdown(
                            raw = block.text,
                            linkColor = MaterialTheme.colorScheme.primary,
                            codeBackground = MaterialTheme.colorScheme.surfaceContainerHigh,
                            onOpenNote = onOpenNote,
                            onOpenUrl = { url -> runCatching { uriHandler.openUri(url) } },
                        ),
                        style = style,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(top = if (index == 0) 0.dp else 6.dp),
                    )
                }

                is AgentMarkdownBlock.BulletItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.indent.coerceAtMost(4) * 14).dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = if (block.indent == 0) "\u2022" else "\u25e6",
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = buildAgentInlineMarkdown(
                                raw = block.text,
                                linkColor = MaterialTheme.colorScheme.primary,
                                codeBackground = MaterialTheme.colorScheme.surfaceContainerHigh,
                                onOpenNote = onOpenNote,
                                onOpenUrl = { url -> runCatching { uriHandler.openUri(url) } },
                            ),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }

                is AgentMarkdownBlock.NumberedItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.indent.coerceAtMost(4) * 14).dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = "${block.number}.",
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = buildAgentInlineMarkdown(
                                raw = block.text,
                                linkColor = MaterialTheme.colorScheme.primary,
                                codeBackground = MaterialTheme.colorScheme.surfaceContainerHigh,
                                onOpenNote = onOpenNote,
                                onOpenUrl = { url -> runCatching { uriHandler.openUri(url) } },
                            ),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }

                is AgentMarkdownBlock.Blockquote -> {
                    Row(
                        modifier = Modifier.padding(vertical = 2.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .width(3.dp)
                                .height(20.dp)
                                .background(
                                    MaterialTheme.colorScheme.primary.copy(alpha = 0.6f),
                                    RoundedCornerShape(1.5.dp),
                                ),
                        )
                        Text(
                            text = buildAgentInlineMarkdown(
                                raw = block.text,
                                linkColor = MaterialTheme.colorScheme.primary,
                                codeBackground = MaterialTheme.colorScheme.surfaceContainerHigh,
                                onOpenNote = onOpenNote,
                                onOpenUrl = { url -> runCatching { uriHandler.openUri(url) } },
                            ),
                            style = MaterialTheme.typography.bodyLarge,
                            fontStyle = FontStyle.Italic,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }

                is AgentMarkdownBlock.CodeBlock -> {
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = block.code,
                            style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier
                                .horizontalScroll(rememberScrollState())
                                .padding(10.dp),
                        )
                    }
                }

                AgentMarkdownBlock.Divider -> {
                    HorizontalDivider(
                        color = MaterialTheme.colorScheme.outlineVariant,
                        modifier = Modifier.padding(vertical = 4.dp),
                    )
                }

                is AgentMarkdownBlock.Paragraph -> {
                    Text(
                        text = buildAgentInlineMarkdown(
                            raw = block.text,
                            linkColor = MaterialTheme.colorScheme.primary,
                            codeBackground = MaterialTheme.colorScheme.surfaceContainerHigh,
                            onOpenNote = onOpenNote,
                            onOpenUrl = { url -> runCatching { uriHandler.openUri(url) } },
                        ),
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
        }
    }
}

private val AGENT_INLINE_REGEX = Regex(
    """(`[^`\r\n]+`|\*\*[^*\r\n]+\*\*|\[[^\]\r\n]+\]\([^)\r\n]+\)|https?://\S+|[\p{L}0-9_-]+(?:/[\p{L}0-9_-]+)*\.md)"""
)

private fun buildAgentInlineMarkdown(
    raw: String,
    linkColor: Color,
    codeBackground: Color,
    onOpenNote: (String) -> Unit,
    onOpenUrl: (String) -> Unit,
): AnnotatedString {
    val builder = AnnotatedString.Builder()
    var cursor = 0
    val linkStyle = TextLinkStyles(
        style = SpanStyle(
            color = linkColor,
            textDecoration = TextDecoration.Underline,
            fontWeight = FontWeight.Medium,
        )
    )

    for (match in AGENT_INLINE_REGEX.findAll(raw)) {
        val start = match.range.first
        val end = match.range.last + 1
        if (start < cursor) continue
        if (start > cursor) {
            builder.append(raw.substring(cursor, start))
        }

        val token = match.value
        when {
            token.startsWith("`") && token.endsWith("`") && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val notePath = AgentMarkdownBlock.resolveNoteTarget(inner)
                val spanStart = builder.length
                if (notePath != null) {
                    val annotation = LinkAnnotation.Clickable(
                        tag = "note:$notePath",
                        styles = linkStyle,
                    ) {
                        onOpenNote(notePath)
                    }
                    builder.pushLink(annotation)
                    builder.append(inner)
                    builder.pop()
                } else {
                    builder.append(inner)
                }
                builder.addStyle(
                    SpanStyle(fontFamily = FontFamily.Monospace, background = codeBackground),
                    start = spanStart,
                    end = builder.length,
                )
            }
            token.startsWith("**") && token.endsWith("**") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val spanStart = builder.length
                builder.append(inner)
                builder.addStyle(SpanStyle(fontWeight = FontWeight.Bold), spanStart, builder.length)
            }
            token.startsWith("[") -> {
                val splitIdx = token.indexOf("](")
                if (splitIdx > 0 && token.endsWith(")")) {
                    val label = token.substring(1, splitIdx)
                    val target = token.substring(splitIdx + 2, token.length - 1)
                    val notePath = AgentMarkdownBlock.resolveNoteTarget(target)
                    if (notePath != null) {
                        val annotation = LinkAnnotation.Clickable(
                            tag = "note:$notePath",
                            styles = linkStyle,
                        ) {
                            onOpenNote(notePath)
                        }
                        builder.pushLink(annotation)
                        builder.append(label)
                        builder.pop()
                    } else if (target.startsWith("http://", ignoreCase = true) ||
                        target.startsWith("https://", ignoreCase = true)
                    ) {
                        val annotation = LinkAnnotation.Clickable(
                            tag = "url:$target",
                            styles = linkStyle,
                        ) {
                            onOpenUrl(target)
                        }
                        builder.pushLink(annotation)
                        builder.append(label)
                        builder.pop()
                    } else {
                        builder.append(label)
                    }
                } else {
                    builder.append(token)
                }
            }
            token.startsWith("http://", ignoreCase = true) || token.startsWith("https://", ignoreCase = true) -> {
                val annotation = LinkAnnotation.Clickable(
                    tag = "url:$token",
                    styles = linkStyle,
                ) {
                    onOpenUrl(token)
                }
                builder.pushLink(annotation)
                builder.append(token)
                builder.pop()
            }
            else -> {
                val prevChar = if (start > 0) raw[start - 1] else null
                if (prevChar == '/' || prevChar == '(' || prevChar == ':') {
                    builder.append(token)
                } else {
                    val notePath = AgentMarkdownBlock.resolveNoteTarget(token)
                    if (notePath != null) {
                        val annotation = LinkAnnotation.Clickable(
                            tag = "note:$notePath",
                            styles = linkStyle,
                        ) {
                            onOpenNote(notePath)
                        }
                        builder.pushLink(annotation)
                        builder.append(token)
                        builder.pop()
                    } else {
                        builder.append(token)
                    }
                }
            }
        }
        cursor = end
    }

    if (cursor < raw.length) {
        builder.append(raw.substring(cursor))
    }
    return builder.toAnnotatedString()
}
