package io.f7z.spiti.ui.editor

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.NoteChangeDayGroup
import io.f7z.spiti.domain.workspace.NoteChangeEntry
import io.f7z.spiti.domain.workspace.NoteChangeInput
import io.f7z.spiti.domain.workspace.NoteDiffLine
import io.f7z.spiti.domain.workspace.NoteDiffLineKind
import io.f7z.spiti.domain.workspace.NoteLineDiff
import io.f7z.spiti.ui.shell.ProfileAvatar
import uniffi.notes_peer.PeerNoteChange
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

private enum class ChangeDisplayMode(val label: String) {
    DIFF("Changes"),
    FULL("Full Note"),
}

private object ChangeDiffPalette {
    val addedLightText = Color(0xFF14702E)
    val addedDarkText = Color(0xFF6BE085)
    val removedLightText = Color(0xFFAD1A1A)
    val removedDarkText = Color(0xFFFF7A75)
    val addedLightBg = Color(0x2115803D)
    val addedDarkBg = Color(0x384ADE80)
    val removedLightBg = Color(0x1FB91C1C)
    val removedDarkBg = Color(0x38F87171)
}

fun mapPeerNoteChanges(
    rawChanges: List<PeerNoteChange>,
    localDisplayName: String,
    roster: HouseholdRoster?,
): List<NoteChangeEntry> {
    return rawChanges.mapIndexed { index, raw ->
        NoteChangeEntry.from(
            change = NoteChangeInput(
                id = raw.id,
                timestampMs = raw.timestampMs,
                authorId = raw.authorId,
                authorName = raw.authorName,
                agentSessionId = raw.agentSessionId,
                agentSessionTitle = raw.agentSessionTitle,
                isLocalDevice = raw.isLocalDevice,
                isFolderSync = raw.isFolderSync,
                isRestore = raw.isRestore,
                markdown = raw.markdown,
                previousMarkdown = raw.previousMarkdown,
                addedLines = raw.addedLines.toInt(),
                removedLines = raw.removedLines.toInt(),
            ),
            isCurrent = index == 0,
            localDisplayName = localDisplayName,
            roster = roster,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteChangesScreen(
    noteTitle: String,
    isLocked: Boolean,
    changes: List<NoteChangeEntry>,
    roster: HouseholdRoster?,
    localAvatarBytes: ByteArray?,
    onBack: () -> Unit,
    onRestoreVersion: (markdown: String) -> Unit,
    isLoading: Boolean = false,
    initialSelectedChangeId: String? = null,
    modifier: Modifier = Modifier,
) {
    var selectedChangeId by rememberSaveable { mutableStateOf(initialSelectedChangeId) }
    val selectedChange = remember(selectedChangeId, changes) {
        selectedChangeId?.let { id -> changes.firstOrNull { it.id == id } }
    }

    BackHandler(enabled = selectedChange != null) {
        selectedChangeId = null
    }

    if (selectedChange != null) {
        val avatar = remember(selectedChange, roster, localAvatarBytes) {
            if (selectedChange.isFolderSync || selectedChange.isAgentEdit) {
                null
            } else {
                roster?.avatarBytesForAuthor(
                    authorId = selectedChange.authorId,
                    isLocalDevice = selectedChange.isLocalDevice,
                    localAvatarBytes = localAvatarBytes,
                ) ?: if (selectedChange.isLocalDevice) localAvatarBytes else null
            }
        }
        NoteChangeDetailScreen(
            change = selectedChange,
            authorAvatarBytes = avatar,
            noteTitle = noteTitle,
            isLocked = isLocked,
            onBack = { selectedChangeId = null },
            onRestoreVersion = { restoredMarkdown ->
                onRestoreVersion(restoredMarkdown)
                selectedChangeId = null
            },
            modifier = modifier,
        )
        return
    }

    val dayGroups = remember(changes) { NoteChangeDayGroup.group(changes) }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("note-changes-screen"),
        topBar = {
            TopAppBar(
                title = { Text("Changes") },
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("changes-back-button"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        when {
            isLoading && changes.isEmpty() -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator()
                }
            }
            changes.isEmpty() -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding)
                        .padding(24.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.History,
                            contentDescription = null,
                            modifier = Modifier.size(44.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = "No Changes Yet",
                            style = MaterialTheme.typography.titleMedium,
                        )
                        Text(
                            text = "Saved edits to this note will appear here.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
            else -> {
                val flatIndexById = remember(changes) {
                    changes.mapIndexed { idx, entry -> entry.id to idx }.toMap()
                }
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding)
                        .testTag("note-changes-list"),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    dayGroups.forEach { group ->
                        item(key = "header-${group.id}") {
                            Text(
                                text = group.title,
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(top = 6.dp, bottom = 2.dp),
                            )
                        }
                        itemsIndexed(
                            items = group.changes,
                            key = { _, entry -> entry.id },
                        ) { _, entry ->
                            val avatar = remember(entry, roster, localAvatarBytes) {
                                if (entry.isFolderSync || entry.isAgentEdit) {
                                    null
                                } else {
                                    roster?.avatarBytesForAuthor(
                                        authorId = entry.authorId,
                                        isLocalDevice = entry.isLocalDevice,
                                        localAvatarBytes = localAvatarBytes,
                                    ) ?: if (entry.isLocalDevice) localAvatarBytes else null
                                }
                            }
                            val flatIndex = flatIndexById[entry.id] ?: 0
                            NoteChangeRowCard(
                                change = entry,
                                authorAvatarBytes = avatar,
                                onClick = { selectedChangeId = entry.id },
                                modifier = Modifier.testTag("change-row-$flatIndex"),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NoteChangeRowCard(
    change: NoteChangeEntry,
    authorAvatarBytes: ByteArray?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val isDark = isSystemInDarkTheme()
    val timeText = remember(change.timestamp) {
        val ts = change.timestamp ?: return@remember "Earlier"
        DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)
            .withLocale(Locale.getDefault())
            .withZone(ZoneId.systemDefault())
            .format(ts)
    }

    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            AuthorBadge(change = change, avatarBytes = authorAvatarBytes, sizeDp = 36)

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = change.displayAuthorLabel,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (change.isAgentEdit) {
                        RevisionBadge(
                            label = "Agent",
                            containerColor = MaterialTheme.colorScheme.tertiaryContainer,
                            contentColor = MaterialTheme.colorScheme.onTertiaryContainer,
                        )
                    }
                    if (change.isCurrent) {
                        RevisionBadge(
                            label = "Current",
                            containerColor = MaterialTheme.colorScheme.primaryContainer,
                            contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                        )
                    }
                    if (change.isRestore) {
                        RevisionBadge(
                            label = "Restored",
                            containerColor = MaterialTheme.colorScheme.secondaryContainer,
                            contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                        )
                    }
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = timeText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        text = "\u00B7",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    DiffStatsInline(change = change, isDark = isDark)
                }

                val snippet = change.previewSnippet
                if (!snippet.isNullOrBlank()) {
                    Text(
                        text = snippet,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            Icon(
                imageVector = Icons.Default.ChevronRight,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.align(Alignment.CenterVertically),
            )
        }
    }
}

@Composable
private fun AuthorBadge(
    change: NoteChangeEntry,
    avatarBytes: ByteArray?,
    sizeDp: Int,
) {
    when {
        change.isAgentEdit -> {
            Surface(
                color = MaterialTheme.colorScheme.primaryContainer,
                shape = CircleShape,
                modifier = Modifier.size(sizeDp.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.Default.AutoAwesome,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size((sizeDp * 0.52f).dp),
                    )
                }
            }
        }
        change.isFolderSync -> {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                shape = CircleShape,
                modifier = Modifier.size(sizeDp.dp),
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.Default.Folder,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size((sizeDp * 0.52f).dp),
                    )
                }
            }
        }
        else -> {
            ProfileAvatar(
                avatarBytes = avatarBytes,
                name = change.authorName,
                size = sizeDp.dp,
            )
        }
    }
}

@Composable
private fun RevisionBadge(
    label: String,
    containerColor: Color,
    contentColor: Color,
) {
    Surface(
        color = containerColor,
        contentColor = contentColor,
        shape = RoundedCornerShape(999.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp),
        )
    }
}

@Composable
private fun DiffStatsInline(
    change: NoteChangeEntry,
    isDark: Boolean,
) {
    when {
        change.isInitialCreation -> {
            Text(
                text = "Created note",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        change.addedLines == 0 && change.removedLines == 0 -> {
            Text(
                text = if (change.isRestore) "Restored earlier version" else "Updated",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        else -> {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (change.addedLines > 0) {
                    Text(
                        text = "+${change.addedLines}",
                        style = MaterialTheme.typography.bodySmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Medium,
                        ),
                        color = if (isDark) ChangeDiffPalette.addedDarkText else ChangeDiffPalette.addedLightText,
                    )
                }
                if (change.removedLines > 0) {
                    Text(
                        text = "\u2212${change.removedLines}",
                        style = MaterialTheme.typography.bodySmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Medium,
                        ),
                        color = if (isDark) ChangeDiffPalette.removedDarkText else ChangeDiffPalette.removedLightText,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteChangeDetailScreen(
    change: NoteChangeEntry,
    authorAvatarBytes: ByteArray?,
    noteTitle: String,
    isLocked: Boolean,
    onBack: () -> Unit,
    onRestoreVersion: (markdown: String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val isDark = isSystemInDarkTheme()
    var displayMode by rememberSaveable(change.id) {
        mutableStateOf(if (change.isInitialCreation) ChangeDisplayMode.FULL else ChangeDisplayMode.DIFF)
    }
    var confirmsRestore by remember { mutableStateOf(false) }

    val hunks = remember(change.previousMarkdown, change.markdown) {
        NoteLineDiff.hunks(
            previous = change.previousMarkdown,
            current = change.markdown,
            contextLines = 2,
        )
    }

    val fullTimestampText = remember(change.timestamp) {
        val ts = change.timestamp ?: return@remember "Earlier"
        DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
            .withLocale(Locale.getDefault())
            .withZone(ZoneId.systemDefault())
            .format(ts)
    }

    val titleText = if (change.isCurrent) "Current Version" else fullTimestampText

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .testTag("change-detail-screen"),
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = titleText,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("change-detail-back"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to changes")
                    }
                },
            )
        },
        bottomBar = {
            if (!change.isCurrent) {
                Surface(
                    tonalElevation = 2.dp,
                    shadowElevation = 4.dp,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (isLocked) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                modifier = Modifier.testTag("changes-locked-notice"),
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Lock,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Text(
                                    text = "Unlock this note to restore an earlier version.",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        Button(
                            onClick = { confirmsRestore = true },
                            enabled = !isLocked,
                            modifier = Modifier
                                .fillMaxWidth()
                                .testTag("restore-version-button"),
                        ) {
                            Icon(Icons.Default.Restore, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.size(8.dp))
                            Text("Restore This Version")
                        }
                    }
                }
            }
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("change-detail-metadata"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    AuthorBadge(change = change, avatarBytes = authorAvatarBytes, sizeDp = 40)
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = change.displayAuthorLabel,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "$fullTimestampText \u00B7 ${change.changeSummaryText}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            SingleChoiceSegmentedButtonRow(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("change-view-mode-picker"),
            ) {
                ChangeDisplayMode.entries.forEachIndexed { idx, mode ->
                    SegmentedButton(
                        selected = displayMode == mode,
                        onClick = { displayMode = mode },
                        shape = SegmentedButtonDefaults.itemShape(
                            index = idx,
                            count = ChangeDisplayMode.entries.size,
                        ),
                        modifier = Modifier.testTag(
                            if (mode == ChangeDisplayMode.DIFF) "change-mode-diff" else "change-mode-full"
                        ),
                    ) {
                        Text(mode.label)
                    }
                }
            }

            if (displayMode == ChangeDisplayMode.DIFF) {
                if (hunks.isEmpty()) {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(24.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = "No text differences in this version.",
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                } else {
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .testTag("change-diff-card"),
                    ) {
                        Column(modifier = Modifier.fillMaxWidth()) {
                            hunks.forEachIndexed { hunkIdx, hunk ->
                                if (hunk.skippedBeforeCount > 0) {
                                    Surface(
                                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                        modifier = Modifier.fillMaxWidth(),
                                    ) {
                                        val word = if (hunk.skippedBeforeCount == 1) "line" else "lines"
                                        Text(
                                            text = "${hunk.skippedBeforeCount} unchanged $word",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                                        )
                                    }
                                }
                                hunk.lines.forEach { line ->
                                    DiffLineRow(line = line, isDark = isDark)
                                }
                                if (hunkIdx < hunks.lastIndex) {
                                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                                }
                            }
                        }
                    }
                }
            } else {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("change-full-note-card"),
                ) {
                    Text(
                        text = change.markdown.ifEmpty { "(Empty note)" },
                        style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                    )
                }
            }

            Spacer(Modifier.height(16.dp))
        }
    }

    if (confirmsRestore) {
        AlertDialog(
            onDismissRequest = { confirmsRestore = false },
            title = { Text("Restore this version?") },
            text = {
                Text(
                    "This replaces \u201C$noteTitle\u201D with the version from $fullTimestampText. " +
                        "Your current version stays in Changes."
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmsRestore = false
                        onRestoreVersion(change.markdown)
                    },
                    modifier = Modifier.testTag("confirm-restore-button"),
                ) {
                    Text("Restore")
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmsRestore = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun DiffLineRow(
    line: NoteDiffLine,
    isDark: Boolean,
) {
    val bgColor = when (line.kind) {
        NoteDiffLineKind.ADDED -> if (isDark) ChangeDiffPalette.addedDarkBg else ChangeDiffPalette.addedLightBg
        NoteDiffLineKind.REMOVED -> if (isDark) ChangeDiffPalette.removedDarkBg else ChangeDiffPalette.removedLightBg
        NoteDiffLineKind.CONTEXT -> Color.Transparent
    }
    val textColor = when (line.kind) {
        NoteDiffLineKind.ADDED -> if (isDark) ChangeDiffPalette.addedDarkText else ChangeDiffPalette.addedLightText
        NoteDiffLineKind.REMOVED -> if (isDark) ChangeDiffPalette.removedDarkText else ChangeDiffPalette.removedLightText
        NoteDiffLineKind.CONTEXT -> MaterialTheme.colorScheme.onSurface
    }
    val prefix = when (line.kind) {
        NoteDiffLineKind.ADDED -> "+"
        NoteDiffLineKind.REMOVED -> "\u2212"
        NoteDiffLineKind.CONTEXT -> " "
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(bgColor)
            .padding(horizontal = 12.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = prefix,
            style = MaterialTheme.typography.bodySmall.copy(
                fontFamily = FontFamily.Monospace,
                fontWeight = FontWeight.Bold,
            ),
            color = textColor,
        )
        Text(
            text = line.text,
            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
            color = textColor,
            modifier = Modifier.weight(1f),
        )
    }
}
