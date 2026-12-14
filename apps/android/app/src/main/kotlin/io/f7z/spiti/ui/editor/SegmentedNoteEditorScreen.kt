package io.f7z.spiti.ui.editor

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.AutocompleteTrigger
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.EditorInteractionMode
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.ProseSegment
import io.f7z.spiti.domain.markdown.SegmentedDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.markdown.SmartURLPaste
import io.f7z.spiti.domain.markdown.StandaloneImageSegment
import io.f7z.spiti.domain.markdown.Utf16Range
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.PresenceInput
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.shell.ProfileAvatar
import io.f7z.spiti.ui.theme.buildSpitiTypography
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.Normalizer
import java.util.Locale

private val COLLABORATOR_PALETTE = listOf(
    Color(0xFF4F46E5),
    Color(0xFF2563EB),
    Color(0xFFDC2626),
    Color(0xFF0D9488),
    Color(0xFF16A34A),
    Color(0xFF9333EA),
    Color(0xFFEA580C),
    Color(0xFFDB2777),
)

internal fun collaboratorColorForName(name: String): Color {
    val key = Normalizer.normalize(name, Normalizer.Form.NFC).lowercase(Locale.ROOT)
    var hash = 2166136261u
    for (b in key.toByteArray(Charsets.UTF_8)) {
        hash = (hash xor b.toUInt()) * 16777619u
    }
    return COLLABORATOR_PALETTE[(hash % COLLABORATOR_PALETTE.size.toUInt()).toInt()]
}

@Composable
fun SegmentedNoteEditorScreen(
    notePath: String,
    state: WorkspaceUiState,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    onSaveAsset: suspend (assetPath: String, bytes: ByteArray) -> Boolean,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onEditingModeChange: (Boolean) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit = {},
    onPresenceSelectionChange: (start: Int?, end: Int?) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
) {
    SegmentedNoteEditorScreen(
        notePath = notePath,
        markdown = state.notesMap[notePath].orEmpty(),
        isEditing = state.isEditingNote,
        isPendingSync = notePath in state.pendingPaths,
        roster = state.roster,
        collaborators = state.collaborators,
        autoHidePropertyKeys = state.autoHidePropertyKeys,
        workspaceIndex = state.index,
        notesMap = state.notesMap,
        appearance = state.resolvedAppearance(notePath),
        assetRevision = state.assetRevision,
        onSaveNote = onSaveNote,
        onSaveLinkedNote = onSaveLinkedNote,
        onSaveAsset = onSaveAsset,
        readAssetBytes = readAssetBytes,
        onEditingModeChange = onEditingModeChange,
        onOpenNote = onOpenNote,
        onOpenTag = onOpenTag,
        onOpenPendingSubNote = onOpenPendingSubNote,
        onPresenceSelectionChange = onPresenceSelectionChange,
        modifier = modifier,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SegmentedNoteEditorScreen(
    notePath: String,
    markdown: String,
    isEditing: Boolean,
    isPendingSync: Boolean,
    roster: HouseholdRoster?,
    collaborators: List<PresenceInput>,
    autoHidePropertyKeys: List<String>,
    workspaceIndex: WorkspaceIndex,
    notesMap: Map<String, String>,
    appearance: AppearanceSettings = AppearanceSettings.DEFAULT,
    assetRevision: Int = 0,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    onSaveAsset: suspend (assetPath: String, bytes: ByteArray) -> Boolean,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onEditingModeChange: (Boolean) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit = {},
    onPresenceSelectionChange: (start: Int?, end: Int?) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
) {
    val doc = remember(markdown) { NoteDocument(markdown) }
    val interactionMode = when {
        doc.isLocked -> EditorInteractionMode.Locked
        isEditing -> EditorInteractionMode.Editing
        else -> EditorInteractionMode.Reading
    }

    val effectiveCollaborators = remember(doc.isLocked, collaborators) {
        if (doc.isLocked) emptyList() else collaborators
    }

    val typography = remember(appearance) { buildSpitiTypography(appearance) }

    var propertiesExpanded by remember(notePath, doc.isContact) {
        mutableStateOf(doc.isContact)
    }
    var showIconPicker by remember(notePath) { mutableStateOf(false) }
    var showPropertiesSheet by remember(notePath) { mutableStateOf(false) }
    var lightboxPayload by remember { mutableStateOf<PhotoLightboxPayload?>(null) }
    var mediaError by remember { mutableStateOf<String?>(null) }

    val scope = rememberCoroutineScope()

    fun applyPropertyChange(change: NotePropertyChange) {
        if (doc.isLocked) return
        val updated = change.applyTo(markdown)
        if (updated != markdown) {
            onSaveNote(notePath, updated)
        }
    }

    MaterialTheme(
        colorScheme = MaterialTheme.colorScheme,
        typography = typography,
    ) {
        Column(
            modifier = modifier
                .fillMaxSize()
                .testTag("segmented-note-screen"),
        ) {
            if (effectiveCollaborators.isNotEmpty()) {
                LivePresenceBanner(
                    collaborators = effectiveCollaborators,
                    roster = roster,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                )
            }

            if (interactionMode == EditorInteractionMode.Editing) {
                EditingModeContent(
                    notePath = notePath,
                    markdown = markdown,
                    doc = doc,
                    isPendingSync = isPendingSync,
                    roster = roster,
                    collaborators = effectiveCollaborators,
                    autoHidePropertyKeys = autoHidePropertyKeys,
                    workspaceIndex = workspaceIndex,
                    propertiesExpanded = propertiesExpanded || doc.isContact,
                    onTogglePropertiesExpanded = { propertiesExpanded = !propertiesExpanded },
                    onOpenIconPicker = { showIconPicker = true },
                    onPropertyChange = ::applyPropertyChange,
                    onSaveNote = { nextSource -> onSaveNote(notePath, nextSource) },
                    onSaveAsset = onSaveAsset,
                    onMediaError = { mediaError = it },
                    onFinishEditing = { nextSource ->
                        if (nextSource != markdown) {
                            onSaveNote(notePath, nextSource)
                        }
                        onPresenceSelectionChange(null, null)
                        onEditingModeChange(false)
                    },
                    onPresenceSelectionChange = onPresenceSelectionChange,
                    modifier = Modifier.weight(1f),
                )
            } else {
                ReadingModeContent(
                    notePath = notePath,
                    markdown = markdown,
                    doc = doc,
                    interactionMode = interactionMode,
                    isPendingSync = isPendingSync,
                    roster = roster,
                    collaborators = effectiveCollaborators,
                    autoHidePropertyKeys = autoHidePropertyKeys,
                    workspaceIndex = workspaceIndex,
                    notesMap = notesMap,
                    assetRevision = assetRevision,
                    propertiesExpanded = propertiesExpanded || doc.isContact,
                    onExpandProperties = {
                        if (!doc.isLocked) {
                            propertiesExpanded = true
                            showPropertiesSheet = true
                        }
                    },
                    onCollapseProperties = { propertiesExpanded = false },
                    onOpenIconPicker = {
                        if (!doc.isLocked) showIconPicker = true
                    },
                    onPropertyChange = ::applyPropertyChange,
                    onBodyChanged = { nextBody ->
                        if (!doc.isLocked) {
                            onSaveNote(notePath, doc.replacingBody(nextBody))
                        }
                    },
                    onSaveNote = onSaveNote,
                    onSaveLinkedNote = onSaveLinkedNote,
                    readAssetBytes = readAssetBytes,
                    onOpenLightbox = { assetPath, alt ->
                        lightboxPayload = PhotoLightboxPayload(assetPath = assetPath, alt = alt)
                    },
                    onOpenNote = onOpenNote,
                    onOpenTag = onOpenTag,
                    onOpenPendingSubNote = onOpenPendingSubNote,
                    onDoubleTapProse = {
                        if (interactionMode == EditorInteractionMode.Reading) {
                            onEditingModeChange(true)
                        }
                    },
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }

    if (showIconPicker && !doc.isLocked) {
        NoteEmojiIconPickerDialog(
            currentIcon = doc.icon,
            onSelectIcon = { icon ->
                showIconPicker = false
                runCatching { applyPropertyChange(NotePropertyChange.SetIcon(icon)) }
            },
            onDismiss = { showIconPicker = false },
        )
    }

    if (showPropertiesSheet && !doc.isLocked) {
        NotePropertiesSheet(
            document = doc,
            roster = roster,
            isReadOnly = doc.isLocked,
            workspacePropertyKeys = workspaceIndex.allPropertyKeys,
            onPropertyChange = ::applyPropertyChange,
            onDismiss = { showPropertiesSheet = false },
        )
    }

    val activeLightbox = lightboxPayload
    if (activeLightbox != null) {
        FullScreenPhotoViewerDialog(
            payload = activeLightbox,
            assetRevision = assetRevision,
            readAssetBytes = readAssetBytes,
            onDismiss = { lightboxPayload = null },
        )
    }

    if (mediaError != null) {
        AlertDialog(
            onDismissRequest = { mediaError = null },
            title = { Text("Photo") },
            text = { Text(mediaError!!) },
            confirmButton = {
                TextButton(onClick = { mediaError = null }) {
                    Text("OK")
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LivePresenceBanner(
    collaborators: List<PresenceInput>,
    roster: HouseholdRoster?,
    modifier: Modifier = Modifier,
) {
    if (collaborators.isEmpty()) return

    FlowRow(
        modifier = modifier
            .fillMaxWidth()
            .testTag("live-presence-banner"),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        collaborators.forEach { peer ->
            val color = collaboratorColorForName(peer.name)
            val matchedMember = remember(peer, roster) {
                roster?.members?.firstOrNull {
                    peer.endpoint.equals(it.id, ignoreCase = true) ||
                        it.name.equals(peer.name, ignoreCase = true)
                }
            }
            val label = if (peer.editing) "${peer.name} is editing\u2026" else peer.name
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = BorderStroke(1.dp, color.copy(alpha = 0.55f)),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (matchedMember?.avatarBytes != null) {
                        ProfileAvatar(
                            avatarBytes = matchedMember.avatarBytes,
                            name = peer.name,
                            size = 18.dp,
                        )
                    } else {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(color),
                        )
                    }
                    Text(
                        text = label,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReadingModeContent(
    notePath: String,
    markdown: String,
    doc: NoteDocument,
    interactionMode: EditorInteractionMode,
    isPendingSync: Boolean,
    roster: HouseholdRoster?,
    collaborators: List<PresenceInput>,
    autoHidePropertyKeys: List<String>,
    workspaceIndex: WorkspaceIndex,
    notesMap: Map<String, String>,
    assetRevision: Int,
    propertiesExpanded: Boolean,
    onExpandProperties: () -> Unit,
    onCollapseProperties: () -> Unit,
    onOpenIconPicker: () -> Unit,
    onPropertyChange: (NotePropertyChange) -> Unit,
    onBodyChanged: (String) -> Unit,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit,
    onDoubleTapProse: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val segmentCache = remember(notePath) { arrayOfNulls<SegmentedDocument>(1) }
    val segmented = remember(doc.body) {
        val parsed = SegmentedDocumentCodec.parse(
            markdown = doc.body,
            preservingIdsFrom = segmentCache[0]?.segments.orEmpty(),
        )
        segmentCache[0] = parsed
        parsed
    }
    val displayTitle = segmented.title.ifBlank { WorkspacePath.displayName(notePath) }
    var focusedItemId by remember(notePath) { mutableStateOf<String?>(null) }

    val childCards = remember(notePath, doc.body, workspaceIndex) {
        workspaceIndex.directoryCards(notePath, doc.body)
    }

    LazyColumn(
        modifier = modifier
            .fillMaxSize()
            .testTag("note-reader-list"),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "note-header") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    PageIconButton(
                        icon = doc.icon,
                        allowsEditing = !doc.isLocked,
                        showPlaceholderWhenUnset = false,
                        onClick = onOpenIconPicker,
                    )
                    Text(
                        text = displayTitle,
                        style = MaterialTheme.typography.headlineMedium,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .weight(1f)
                            .testTag("note-reading-title")
                            .detectDoubleTapWithoutConsumingSingleTap(
                                enabled = interactionMode == EditorInteractionMode.Reading,
                                onDoubleTap = onDoubleTapProse,
                            ),
                    )
                }

                if (doc.isLocked || isPendingSync) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (doc.isLocked) {
                            val lockerLabel = doc.lockedBy?.let {
                                NotePropertiesHelper.personLabel(it, roster)
                            }
                            Surface(
                                color = MaterialTheme.colorScheme.secondaryContainer,
                                shape = RoundedCornerShape(999.dp),
                                modifier = Modifier.testTag("note-locked-badge"),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Icon(Icons.Default.Lock, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text(
                                        text = if (lockerLabel != null) "Locked by $lockerLabel" else "Locked",
                                        style = MaterialTheme.typography.labelSmall,
                                    )
                                }
                            }
                        }
                        if (isPendingSync) {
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

        if (doc.hasDisplayableProperties || doc.isContact || propertiesExpanded) {
            item(key = "note-properties") {
                if (doc.isContact || (propertiesExpanded && !doc.isLocked)) {
                    InlinePropertiesPanel(
                        document = doc,
                        roster = roster,
                        isReadOnly = doc.isLocked,
                        workspacePropertyKeys = workspaceIndex.allPropertyKeys,
                        onPropertyChange = onPropertyChange,
                        onCollapse = if (doc.isContact) null else onCollapseProperties,
                    )
                } else {
                    NotePropertiesSummaryHeader(
                        document = doc,
                        roster = roster,
                        autoHideKeys = autoHidePropertyKeys,
                        isReadOnly = doc.isLocked,
                        onExpand = onExpandProperties,
                    )
                }
            }
        }

        if (segmented.segments.isEmpty()) {
            item(key = "note-empty") {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .detectDoubleTapWithoutConsumingSingleTap(
                            enabled = interactionMode == EditorInteractionMode.Reading,
                            onDoubleTap = onDoubleTapProse,
                        ),
                ) {
                    Column(
                        modifier = Modifier.padding(18.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(
                            text = if (doc.isLocked) "This locked note has no body content." else "This note is empty.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (!doc.isLocked) {
                            OutlinedButton(
                                onClick = onDoubleTapProse,
                                modifier = Modifier.testTag("empty-note-edit-button"),
                            ) {
                                Icon(Icons.Default.Edit, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.size(6.dp))
                                Text("Edit Note")
                            }
                        }
                    }
                }
            }
        } else {
            itemsIndexed(
                items = segmented.segments,
                key = { _, seg -> seg.id },
            ) { index, segment ->
                when (segment) {
                    is ProseSegment -> {
                        val segmentRange = segmented.segmentRanges.getOrNull(index)
                        val segmentCollaborators = remember(collaborators, segmentRange) {
                            if (segmentRange == null) {
                                emptyList()
                            } else {
                                collaborators.mapNotNull { peer ->
                                    val start = peer.selectionStart ?: return@mapNotNull null
                                    val end = maxOf(start, peer.selectionEnd ?: start)
                                    if (start in segmentRange.start..segmentRange.endExclusive ||
                                        end in segmentRange.start..segmentRange.endExclusive
                                    ) {
                                        val localStart = (start - segmentRange.start).coerceIn(0, segment.markdown.length)
                                        val localEnd = (end - segmentRange.start).coerceIn(localStart, segment.markdown.length)
                                        peer.copy(selectionStart = localStart, selectionEnd = localEnd)
                                    } else {
                                        null
                                    }
                                }
                            }
                        }
                        MarkdownReadContent(
                            markdown = segment.markdown,
                            sourcePath = notePath,
                            notesMap = notesMap,
                            roster = roster,
                            assetRevision = assetRevision,
                            readAssetBytes = readAssetBytes,
                            onOpenLightbox = onOpenLightbox,
                            onOpenNote = onOpenNote,
                            onOpenTag = onOpenTag,
                            collaborators = segmentCollaborators,
                            onDoubleTap = if (interactionMode == EditorInteractionMode.Reading) {
                                onDoubleTapProse
                            } else {
                                null
                            },
                        )
                    }
                    is ChecklistSegment -> {
                        ChecklistSection(
                            segment = segment,
                            segmentIndex = index,
                            parentPath = notePath,
                            persistedBody = doc.body,
                            persistedDocument = segmented,
                            isLocked = doc.isLocked,
                            notesMap = notesMap,
                            workspaceIndex = workspaceIndex,
                            roster = roster,
                            focusedItemId = focusedItemId,
                            onFocusItem = { focusedItemId = it },
                            onBodyChanged = onBodyChanged,
                            onSaveNote = onSaveNote,
                            onSaveLinkedNote = onSaveLinkedNote,
                            onOpenNote = onOpenNote,
                            onOpenPendingSubNote = onOpenPendingSubNote,
                        )
                    }
                    is StandaloneImageSegment -> {
                        InlinePhotoCard(
                            relativePath = segment.relativePath,
                            altText = segment.altText,
                            sourcePath = notePath,
                            assetRevision = assetRevision,
                            readAssetBytes = readAssetBytes,
                            onOpenLightbox = onOpenLightbox,
                        )
                    }
                }
            }
        }

        if (childCards.isNotEmpty()) {
            item(key = "child-cards-header") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    HorizontalDivider(
                        color = MaterialTheme.colorScheme.outlineVariant,
                        modifier = Modifier.padding(top = 6.dp),
                    )
                    Text(
                        text = "In this folder",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            items(items = childCards, key = { "child-${it.path}" }) { entry ->
                FolderChildSummaryCard(
                    entry = entry,
                    onClick = { onOpenNote(entry.path) },
                )
            }
        }
    }
}

@Composable
private fun EditingModeContent(
    notePath: String,
    markdown: String,
    doc: NoteDocument,
    isPendingSync: Boolean,
    roster: HouseholdRoster?,
    collaborators: List<PresenceInput>,
    autoHidePropertyKeys: List<String>,
    workspaceIndex: WorkspaceIndex,
    propertiesExpanded: Boolean,
    onTogglePropertiesExpanded: () -> Unit,
    onOpenIconPicker: () -> Unit,
    onPropertyChange: (NotePropertyChange) -> Unit,
    onSaveNote: (String) -> Unit,
    onSaveAsset: suspend (assetPath: String, bytes: ByteArray) -> Boolean,
    onMediaError: (String) -> Unit,
    onFinishEditing: (String) -> Unit,
    onPresenceSelectionChange: (start: Int?, end: Int?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val rosterLookup = remember(roster) { roster?.asRosterLookup() }

    var fieldValue by remember(notePath) {
        mutableStateOf(
            TextFieldValue(
                text = doc.body,
                selection = TextRange(doc.body.length),
            )
        )
    }
    var hasDirtyEdit by remember(notePath) { mutableStateOf(false) }
    var activeTextLayout by remember { mutableStateOf<TextLayoutResult?>(null) }

    val latestDoc by rememberUpdatedState(doc)
    val latestFieldValue by rememberUpdatedState(fieldValue)
    val latestHasDirtyEdit by rememberUpdatedState(hasDirtyEdit)
    val latestOnSaveNote by rememberUpdatedState(onSaveNote)
    val latestOnPresenceSelectionChange by rememberUpdatedState(onPresenceSelectionChange)

    val photoPicker = rememberPhotoAttachmentPicker(
        notePath = notePath,
        onPhotoReady = { assetPath, jpegBytes, markdownSnippet ->
            scope.launch {
                if (latestDoc.isLocked) return@launch
                val saved = onSaveAsset(assetPath, jpegBytes)
                if (!saved) {
                    onMediaError("Couldn't save photo attachment.")
                    return@launch
                }
                if (latestDoc.isLocked) return@launch
                val prefix = if (fieldValue.text.isNotEmpty() && !fieldValue.text.endsWith("\n")) "\n\n" else ""
                val updated = MarkdownFormattingActions.insertSnippet(fieldValue, "$prefix$markdownSnippet\n")
                fieldValue = updated
                hasDirtyEdit = false
                latestOnSaveNote(latestDoc.replacingBody(updated.text))
            }
        },
        onError = onMediaError,
    )

    // Accept remote/external updates when there are no local unpersisted edits.
    LaunchedEffect(doc.body) {
        if (!hasDirtyEdit && fieldValue.text != doc.body) {
            fieldValue = TextFieldValue(
                text = doc.body,
                selection = TextRange(fieldValue.selection.start.coerceIn(0, doc.body.length)),
            )
        }
    }

    // Debounced save during typing.
    LaunchedEffect(fieldValue.text, notePath) {
        if (hasDirtyEdit && !latestDoc.isLocked && fieldValue.text != latestDoc.body) {
            delay(400)
            if (!latestDoc.isLocked && fieldValue.text != latestDoc.body) {
                latestOnSaveNote(latestDoc.replacingBody(fieldValue.text))
            }
            hasDirtyEdit = false
        }
    }

    // Report live UTF-16 selection back to presence coordinator.
    LaunchedEffect(fieldValue.selection, notePath) {
        val start = fieldValue.selection.min.coerceIn(0, fieldValue.text.length)
        val end = fieldValue.selection.max.coerceIn(start, fieldValue.text.length)
        onPresenceSelectionChange(start, end)
    }

    DisposableEffect(notePath) {
        onDispose {
            if (latestHasDirtyEdit && !latestDoc.isLocked && latestFieldValue.text != latestDoc.body) {
                latestOnSaveNote(latestDoc.replacingBody(latestFieldValue.text))
            }
            latestOnPresenceSelectionChange(null, null)
        }
    }

    fun handleBodyValueChange(next: TextFieldValue) {
        val previous = fieldValue

        // 1. Check inline property promotion (`Key: value` + Enter right under `# Title`).
        val promoted = doc.promotingLeadingInlineProperty(
            newBody = next.text,
            previousBody = previous.text,
            isContact = doc.isContact,
            roster = rosterLookup,
        )
        if (promoted != null) {
            val promotedDoc = NoteDocument(promoted.source)
            val caret = promotedDoc.body.length
            fieldValue = TextFieldValue(text = promotedDoc.body, selection = TextRange(caret))
            hasDirtyEdit = false
            onSaveNote(promoted.source)
            return
        }

        // 2. Check Smart URL Paste decision when pasting an HTTP(S) URL.
        val pasteDecision = SmartUrlPasteHelper.detectFromSplice(previous, next)
        if (pasteDecision != null) {
            when (pasteDecision) {
                is SmartURLPaste.PasteDecision.WrapSelection -> {
                    val wrapped = MarkdownFormattingActions.applyMarkdownEdit(previous, pasteDecision.edit)
                    fieldValue = wrapped
                    hasDirtyEdit = true
                    return
                }
                is SmartURLPaste.PasteDecision.InsertBareURL -> {
                    val inserted = MarkdownFormattingActions.applyMarkdownEdit(previous, pasteDecision.edit)
                    fieldValue = inserted
                    hasDirtyEdit = true
                    if (SmartURLPaste.isPublicFetchableUrl(pasteDecision.url)) {
                        val originalUrl = pasteDecision.url
                        val preferredRange = pasteDecision.urlRange
                        scope.launch {
                            val title = UrlTitleFetcher.fetchTitle(originalUrl) ?: return@launch
                            val current = fieldValue
                            val curSel = Utf16Range(
                                current.selection.min.coerceIn(0, current.text.length),
                                current.selection.max.coerceIn(0, current.text.length),
                            )
                            val upgrade = SmartURLPaste.upgradeBareUrlEdit(
                                currentText = current.text,
                                originalUrl = originalUrl,
                                preferredRange = preferredRange,
                                title = title,
                                currentSelection = curSel,
                            ) ?: return@launch
                            fieldValue = MarkdownFormattingActions.applyMarkdownEdit(current, upgrade)
                            hasDirtyEdit = true
                        }
                    }
                    return
                }
                SmartURLPaste.PasteDecision.Passthrough -> Unit
            }
        }

        fieldValue = next
        hasDirtyEdit = true
    }

    val caretOffset = fieldValue.selection.min.coerceIn(0, fieldValue.text.length)
    val autocompleteTrigger = remember(fieldValue.text, caretOffset) {
        AutocompleteTrigger.detect(fieldValue.text, caretOffset)
    }
    val autocompleteItems = remember(autocompleteTrigger, roster, workspaceIndex, notePath) {
        if (autocompleteTrigger == null) {
            emptyList()
        } else {
            EditorAutocompleteProvider.buildItems(
                trigger = autocompleteTrigger,
                roster = roster,
                index = workspaceIndex,
                currentNotePath = notePath,
            )
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding(),
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Inline icon + properties bar above the body editor
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                PageIconButton(
                    icon = doc.icon,
                    allowsEditing = true,
                    showPlaceholderWhenUnset = true,
                    onClick = onOpenIconPicker,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = doc.title?.takeIf { it.isNotBlank() } ?: WorkspacePath.displayName(notePath),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (isPendingSync) {
                        Text(
                            text = "Pending sync",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                IconButton(
                    onClick = onTogglePropertiesExpanded,
                    modifier = Modifier.testTag("editor-properties-toggle"),
                ) {
                    Icon(
                        imageVector = Icons.Default.Tune,
                        contentDescription = "Toggle properties",
                        tint = if (propertiesExpanded) {
                            MaterialTheme.colorScheme.primary
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        },
                    )
                }
            }

            if (propertiesExpanded) {
                InlinePropertiesPanel(
                    document = doc,
                    roster = roster,
                    isReadOnly = false,
                    workspacePropertyKeys = workspaceIndex.allPropertyKeys,
                    onPropertyChange = onPropertyChange,
                    onCollapse = if (doc.isContact) null else onTogglePropertiesExpanded,
                )
            } else if (doc.hasDisplayableProperties) {
                NotePropertiesSummaryHeader(
                    document = doc,
                    roster = roster,
                    autoHideKeys = autoHidePropertyKeys,
                    isReadOnly = false,
                    onExpand = onTogglePropertiesExpanded,
                )
            }

            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.surface,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(14.dp),
                ) {
                    BasicTextField(
                        value = fieldValue,
                        onValueChange = ::handleBodyValueChange,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(
                            color = MaterialTheme.colorScheme.onSurface,
                        ),
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        onTextLayout = { activeTextLayout = it },
                        decorationBox = { innerTextField ->
                            if (fieldValue.text.isEmpty()) {
                                Text(
                                    text = "Start writing in Markdown\u2026",
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            innerTextField()
                        },
                        modifier = Modifier
                            .fillMaxSize()
                            .drawBehind {
                                val layout = activeTextLayout ?: return@drawBehind
                                drawCollaboratorIndicators(
                                    layout = layout,
                                    textLength = fieldValue.text.length,
                                    collaborators = collaborators,
                                )
                            }
                            .testTag("note-editor-field"),
                    )
                }
            }
        }

        if (autocompleteTrigger != null && autocompleteItems.isNotEmpty()) {
            EditorAutocompletePopover(
                trigger = autocompleteTrigger,
                items = autocompleteItems,
                onSelect = { chosen ->
                    fieldValue = EditorAutocompleteProvider.applySelection(
                        currentValue = fieldValue,
                        trigger = autocompleteTrigger,
                        item = chosen,
                    )
                    hasDirtyEdit = true
                },
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
            )
        }

        EditorFormattingToolbar(
            value = fieldValue,
            onApplyValue = { next ->
                fieldValue = next
                hasDirtyEdit = true
            },
            onInsertPhoto = { photoPicker.openPicker() },
            onDone = {
                hasDirtyEdit = false
                onFinishEditing(doc.replacingBody(fieldValue.text))
            },
        )
    }
}

/**
 * Lazy sub-note editor screen for an unwritten [PendingSubNote].
 * Writes nothing to workspace storage until the user types beyond `# Title`.
 */
@Composable
fun PendingSubNoteEditorScreen(
    pending: PendingSubNote,
    existingPaths: Set<String>,
    parentMarkdown: String,
    roster: HouseholdRoster?,
    onPromoteAndSave: (PromotedSubNoteResult) -> Unit,
    onCancel: () -> Unit,
    notesMap: Map<String, String> = emptyMap(),
    onSaveChildNote: ((path: String, markdown: String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    var bodyDraft by remember(pending) {
        mutableStateOf(TextFieldValue(text = pending.initialBody, selection = TextRange(pending.initialBody.length)))
    }
    var promotedPath by remember(pending) { mutableStateOf<String?>(null) }
    var promotedChildMarkdown by remember(pending) { mutableStateOf<String?>(null) }
    var lastPersistedBody by remember(pending) { mutableStateOf(pending.initialBody) }

    val latestNotesMap by rememberUpdatedState(notesMap)
    val latestExistingPaths by rememberUpdatedState(existingPaths)
    val latestParentMarkdown by rememberUpdatedState(parentMarkdown)
    val latestRoster by rememberUpdatedState(roster)
    val latestOnPromoteAndSave by rememberUpdatedState(onPromoteAndSave)
    val latestOnSaveChildNote by rememberUpdatedState(onSaveChildNote)

    fun persistIfNonTrivial(nextText: String) {
        val trimmed = nextText.trim()
        val initialTrimmed = pending.initialBody.trim()
        if (trimmed.isEmpty() || trimmed == initialTrimmed) return
        if (nextText == lastPersistedBody) return
        val existingPath = promotedPath
        if (existingPath != null) {
            val baseChild = latestNotesMap[existingPath]?.takeIf { it.isNotBlank() }
                ?: promotedChildMarkdown
            val updatedChild = if (!baseChild.isNullOrBlank()) {
                NoteDocument(baseChild).replacingBody(nextText)
            } else {
                nextText
            }
            promotedChildMarkdown = updatedChild
            lastPersistedBody = nextText
            val saveChild = latestOnSaveChildNote
            if (saveChild != null) {
                saveChild(existingPath, updatedChild)
            } else {
                latestOnPromoteAndSave(
                    PromotedSubNoteResult(
                        parentPath = pending.parentPath,
                        parentMarkdown = latestParentMarkdown,
                        childPath = existingPath,
                        childMarkdown = updatedChild,
                    )
                )
            }
            return
        }
        val targetPath = ChecklistSubNotePromoter.proposedChildPath(pending, latestExistingPaths)
        val promoted = ChecklistSubNotePromoter.promote(
            parentSource = latestParentMarkdown,
            pending = pending,
            childPath = targetPath,
            initialBody = nextText,
            roster = latestRoster,
        ) ?: return
        promotedPath = targetPath
        promotedChildMarkdown = promoted.childMarkdown
        lastPersistedBody = nextText
        latestOnPromoteAndSave(promoted)
    }

    LaunchedEffect(bodyDraft.text, pending) {
        val text = bodyDraft.text
        val trimmed = text.trim()
        if (trimmed.isNotEmpty() && trimmed != pending.initialBody.trim() && text != lastPersistedBody) {
            delay(350)
            persistIfNonTrivial(text)
        }
    }

    DisposableEffect(pending) {
        onDispose {
            persistIfNonTrivial(bodyDraft.text)
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding()
            .padding(16.dp)
            .testTag("pending-subnote-editor"),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = pending.title.ifBlank { "New Sub-Note" },
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            TextButton(
                onClick = {
                    persistIfNonTrivial(bodyDraft.text)
                    onCancel()
                },
                modifier = Modifier.testTag("pending-subnote-done"),
            ) {
                Text("Done")
            }
        }
        OutlinedTextField(
            value = bodyDraft,
            onValueChange = { next ->
                bodyDraft = next
            },
            placeholder = { Text("Add details to create this sub-note\u2026") },
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .testTag("pending-subnote-field"),
        )
    }
}

@Composable
fun MarkdownReadContent(
    markdown: String,
    sourcePath: String,
    notesMap: Map<String, String>,
    roster: HouseholdRoster?,
    assetRevision: Int,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    collaborators: List<PresenceInput> = emptyList(),
    onDoubleTap: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val blocks = remember(markdown) { GfmReadParser.parse(markdown) }
    val uriHandler = LocalUriHandler.current

    SelectionContainer {
        Column(
            modifier = modifier
                .fillMaxWidth()
                .detectDoubleTapWithoutConsumingSingleTap(
                    enabled = onDoubleTap != null,
                    onDoubleTap = { onDoubleTap?.invoke() },
                )
                .testTag("markdown-read-content"),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            blocks.forEach { block ->
                RenderGfmBlock(
                    block = block,
                    sourcePath = sourcePath,
                    notesMap = notesMap,
                    roster = roster,
                    assetRevision = assetRevision,
                    readAssetBytes = readAssetBytes,
                    onOpenLightbox = onOpenLightbox,
                    onOpenNote = onOpenNote,
                    onOpenTag = onOpenTag,
                    onOpenExternalUrl = { url -> runCatching { uriHandler.openUri(url) } },
                    collaborators = collaborators,
                )
            }
        }
    }
}

@Composable
private fun RenderGfmBlock(
    block: GfmBlock,
    sourcePath: String,
    notesMap: Map<String, String>,
    roster: HouseholdRoster?,
    assetRevision: Int,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    collaborators: List<PresenceInput>,
) {
    when (block) {
        is GfmBlock.Heading -> {
            val style = when (block.level) {
                1 -> MaterialTheme.typography.headlineMedium.copy(fontWeight = FontWeight.Bold)
                2 -> MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.SemiBold)
                3 -> MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold)
                else -> MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold)
            }
            InlineMarkdownText(
                text = block.text,
                style = style.copy(color = MaterialTheme.colorScheme.onSurface),
                sourcePath = sourcePath,
                notesMap = notesMap,
                roster = roster,
                onOpenNote = onOpenNote,
                onOpenTag = onOpenTag,
                onOpenExternalUrl = onOpenExternalUrl,
                modifier = Modifier.padding(top = if (block.level <= 2) 4.dp else 2.dp),
            )
        }
        is GfmBlock.Paragraph -> {
            InlineMarkdownText(
                text = block.text,
                style = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
                sourcePath = sourcePath,
                notesMap = notesMap,
                roster = roster,
                onOpenNote = onOpenNote,
                onOpenTag = onOpenTag,
                onOpenExternalUrl = onOpenExternalUrl,
                collaborators = collaborators,
            )
        }
        is GfmBlock.Blockquote -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .padding(vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .clip(RoundedCornerShape(2.dp))
                        .background(MaterialTheme.colorScheme.outline),
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    block.children.forEach { child ->
                        RenderGfmBlock(
                            block = child,
                            sourcePath = sourcePath,
                            notesMap = notesMap,
                            roster = roster,
                            assetRevision = assetRevision,
                            readAssetBytes = readAssetBytes,
                            onOpenLightbox = onOpenLightbox,
                            onOpenNote = onOpenNote,
                            onOpenTag = onOpenTag,
                            onOpenExternalUrl = onOpenExternalUrl,
                            collaborators = emptyList(),
                        )
                    }
                }
            }
        }
        is GfmBlock.CodeBlock -> {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (!block.language.isNullOrBlank()) {
                        Text(
                            text = block.language,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        text = block.code,
                        style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                    )
                }
            }
        }
        is GfmBlock.ListItem -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = (block.indentLevel * 18).dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.Top,
            ) {
                Text(
                    text = block.marker,
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                InlineMarkdownText(
                    text = block.text,
                    style = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
                    sourcePath = sourcePath,
                    notesMap = notesMap,
                    roster = roster,
                    onOpenNote = onOpenNote,
                    onOpenTag = onOpenTag,
                    onOpenExternalUrl = onOpenExternalUrl,
                    modifier = Modifier.weight(1f),
                )
            }
        }
        is GfmBlock.Table -> {
            Surface(
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                color = MaterialTheme.colorScheme.surface,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("markdown-table"),
            ) {
                Column(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                ) {
                    Row(
                        modifier = Modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh),
                    ) {
                        block.headers.forEachIndexed { colIdx, cell ->
                            val align = block.alignments.getOrElse(colIdx) { GfmTableAlignment.LEFT }
                            InlineMarkdownText(
                                text = cell,
                                style = MaterialTheme.typography.bodyMedium.copy(
                                    fontWeight = FontWeight.Bold,
                                    textAlign = align.toTextAlign(),
                                    color = MaterialTheme.colorScheme.onSurface,
                                ),
                                sourcePath = sourcePath,
                                notesMap = notesMap,
                                roster = roster,
                                onOpenNote = onOpenNote,
                                onOpenTag = onOpenTag,
                                onOpenExternalUrl = onOpenExternalUrl,
                                modifier = Modifier
                                    .widthIn(min = 96.dp, max = 220.dp)
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            )
                        }
                    }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    block.rows.forEachIndexed { rowIdx, row ->
                        Row {
                            for (colIdx in block.headers.indices) {
                                val cell = row.getOrElse(colIdx) { "" }
                                val align = block.alignments.getOrElse(colIdx) { GfmTableAlignment.LEFT }
                                InlineMarkdownText(
                                    text = cell,
                                    style = MaterialTheme.typography.bodyMedium.copy(
                                        textAlign = align.toTextAlign(),
                                        color = MaterialTheme.colorScheme.onSurface,
                                    ),
                                    sourcePath = sourcePath,
                                    notesMap = notesMap,
                                    roster = roster,
                                    onOpenNote = onOpenNote,
                                    onOpenTag = onOpenTag,
                                    onOpenExternalUrl = onOpenExternalUrl,
                                    modifier = Modifier
                                        .widthIn(min = 96.dp, max = 220.dp)
                                        .padding(horizontal = 12.dp, vertical = 8.dp),
                                )
                            }
                        }
                        if (rowIdx < block.rows.lastIndex) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        }
                    }
                }
            }
        }
        GfmBlock.HorizontalRule -> {
            HorizontalDivider(
                color = MaterialTheme.colorScheme.outlineVariant,
                modifier = Modifier.padding(vertical = 6.dp),
            )
        }
        is GfmBlock.InlineImage -> {
            InlinePhotoCard(
                relativePath = block.target,
                altText = block.alt,
                sourcePath = sourcePath,
                assetRevision = assetRevision,
                readAssetBytes = readAssetBytes,
                onOpenLightbox = onOpenLightbox,
            )
        }
    }
}

@Composable
private fun InlineMarkdownText(
    text: String,
    style: TextStyle,
    sourcePath: String,
    notesMap: Map<String, String>,
    roster: HouseholdRoster?,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    collaborators: List<PresenceInput> = emptyList(),
    modifier: Modifier = Modifier,
) {
    val primaryColor = MaterialTheme.colorScheme.primary
    val codeBg = MaterialTheme.colorScheme.surfaceContainerHigh
    val annotated = remember(text, sourcePath, notesMap, roster, primaryColor, codeBg) {
        buildInlineMarkdownAnnotatedString(
            text = text,
            sourcePath = sourcePath,
            notesMap = notesMap,
            roster = roster,
            primaryColor = primaryColor,
            codeBg = codeBg,
            onOpenNote = onOpenNote,
            onOpenTag = onOpenTag,
            onOpenExternalUrl = onOpenExternalUrl,
        )
    }
    var textLayout by remember { mutableStateOf<TextLayoutResult?>(null) }

    Text(
        text = annotated,
        style = style,
        onTextLayout = { textLayout = it },
        modifier = modifier.drawBehind {
            val layout = textLayout ?: return@drawBehind
            drawCollaboratorIndicators(
                layout = layout,
                textLength = annotated.text.length,
                collaborators = collaborators,
            )
        },
    )
}

@Composable
private fun FolderChildSummaryCard(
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
        }
    }
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawCollaboratorIndicators(
    layout: TextLayoutResult,
    textLength: Int,
    collaborators: List<PresenceInput>,
) {
    if (collaborators.isEmpty() || textLength < 0) return
    for (peer in collaborators) {
        val rawStart = peer.selectionStart ?: continue
        val rawEnd = peer.selectionEnd ?: rawStart
        val start = rawStart.coerceIn(0, textLength)
        val end = rawEnd.coerceIn(start, textLength)
        val color = collaboratorColorForName(peer.name)

        if (end > start) {
            for (offset in start until end) {
                val box = runCatching { layout.getBoundingBox(offset) }.getOrNull() ?: continue
                drawRect(
                    color = color.copy(alpha = 0.22f),
                    topLeft = Offset(box.left, box.top),
                    size = Size(maxOf(box.width, 2f), box.height),
                )
            }
        }
        val cursorRect = runCatching { layout.getCursorRect(end) }.getOrNull() ?: continue
        drawRect(
            color = color,
            topLeft = Offset(cursorRect.left, cursorRect.top),
            size = Size(2.5f.dp.toPx(), cursorRect.height),
        )
    }
}

private fun Modifier.detectDoubleTapWithoutConsumingSingleTap(
    enabled: Boolean,
    onDoubleTap: () -> Unit,
): Modifier {
    if (!enabled) return this
    return pointerInput(enabled) {
        awaitEachGesture {
            val firstDown = awaitFirstDown(requireUnconsumed = false)
            val firstUp = waitForUpOrCancellation() ?: return@awaitEachGesture
            val secondDown = withTimeoutOrNull(viewConfiguration.doubleTapTimeoutMillis) {
                awaitFirstDown(requireUnconsumed = false)
            } ?: return@awaitEachGesture
            val secondUp = waitForUpOrCancellation() ?: return@awaitEachGesture
            val dx = secondDown.position.x - firstDown.position.x
            val dy = secondDown.position.y - firstDown.position.y
            val slop = viewConfiguration.touchSlop * 2f
            if (dx * dx + dy * dy <= slop * slop && secondUp.uptimeMillis - firstUp.uptimeMillis <= viewConfiguration.doubleTapTimeoutMillis) {
                onDoubleTap()
            }
        }
    }
}

// --- GFM Block & Inline Parsing ---

private enum class GfmTableAlignment {
    LEFT,
    CENTER,
    RIGHT;

    fun toTextAlign(): TextAlign = when (this) {
        LEFT -> TextAlign.Start
        CENTER -> TextAlign.Center
        RIGHT -> TextAlign.End
    }
}

private sealed interface GfmBlock {
    data class Heading(val level: Int, val text: String) : GfmBlock
    data class Paragraph(val text: String) : GfmBlock
    data class Blockquote(val children: List<GfmBlock>) : GfmBlock
    data class CodeBlock(val language: String?, val code: String) : GfmBlock
    data class ListItem(val marker: String, val indentLevel: Int, val text: String) : GfmBlock
    data class Table(
        val alignments: List<GfmTableAlignment>,
        val headers: List<String>,
        val rows: List<List<String>>,
    ) : GfmBlock
    data object HorizontalRule : GfmBlock
    data class InlineImage(val alt: String, val target: String) : GfmBlock
}

private object GfmReadParser {
    private val FENCE_REGEX = Regex("""^[ \t]{0,3}(`{3,}|~{3,})(.*)$""")
    private val HEADING_REGEX = Regex("""^[ \t]{0,3}(#{1,6})[ \t]+(.*)$""")
    private val HR_REGEX = Regex("""^[ \t]{0,3}(?:[-*_][ \t]*){3,}$""")
    private val UNORDERED_LIST_REGEX = Regex("""^([ \t]*)([-+*])[ \t]+(.*)$""")
    private val ORDERED_LIST_REGEX = Regex("""^([ \t]*)(\d+)[.)][ \t]+(.*)$""")
    private val TABLE_DELIMITER_REGEX = Regex("""^\|?\s*:?-{3,}:?(?:\s*\|\s*:?-{3,}:?)*\s*\|?$""")
    private val IMAGE_LINE_REGEX = Regex("""^!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)$""")

    fun parse(markdown: String): List<GfmBlock> {
        if (markdown.isBlank()) return emptyList()
        val lines = markdown.replace("\r\n", "\n").split('\n')
        val out = mutableListOf<GfmBlock>()
        val paragraphBuf = mutableListOf<String>()

        fun flushParagraph() {
            if (paragraphBuf.isEmpty()) return
            val joined = paragraphBuf.joinToString("\n").trim()
            if (joined.isNotEmpty()) {
                out.add(GfmBlock.Paragraph(joined))
            }
            paragraphBuf.clear()
        }

        var i = 0
        while (i < lines.size) {
            val line = lines[i]
            val trimmed = line.trim()

            if (trimmed.isEmpty()) {
                flushParagraph()
                i++
                continue
            }

            val fence = FENCE_REGEX.matchEntire(line)
            if (fence != null) {
                flushParagraph()
                val marker = fence.groupValues[1]
                val lang = fence.groupValues[2].trim().ifEmpty { null }
                val codeLines = mutableListOf<String>()
                i++
                while (i < lines.size) {
                    val cur = lines[i]
                    val curTrim = cur.trim()
                    if (curTrim.startsWith(marker.first()) &&
                        curTrim.takeWhile { it == marker.first() }.length >= marker.length &&
                        curTrim.dropWhile { it == marker.first() }.isBlank()
                    ) {
                        i++
                        break
                    }
                    codeLines.add(cur)
                    i++
                }
                out.add(GfmBlock.CodeBlock(language = lang, code = codeLines.joinToString("\n")))
                continue
            }

            if (i + 1 < lines.size && line.contains('|') && TABLE_DELIMITER_REGEX.matches(lines[i + 1].trim())) {
                flushParagraph()
                val headers = splitTableRow(line)
                val alignments = parseAlignments(lines[i + 1])
                val rows = mutableListOf<List<String>>()
                i += 2
                while (i < lines.size) {
                    val rowLine = lines[i]
                    if (rowLine.isBlank() || !rowLine.contains('|')) break
                    rows.add(splitTableRow(rowLine))
                    i++
                }
                out.add(GfmBlock.Table(alignments = alignments, headers = headers, rows = rows))
                continue
            }

            if (HR_REGEX.matches(line)) {
                flushParagraph()
                out.add(GfmBlock.HorizontalRule)
                i++
                continue
            }

            val heading = HEADING_REGEX.matchEntire(line)
            if (heading != null) {
                flushParagraph()
                out.add(
                    GfmBlock.Heading(
                        level = heading.groupValues[1].length,
                        text = heading.groupValues[2].trim(),
                    )
                )
                i++
                continue
            }

            val image = IMAGE_LINE_REGEX.matchEntire(trimmed)
            if (image != null) {
                flushParagraph()
                out.add(
                    GfmBlock.InlineImage(
                        alt = image.groupValues[1],
                        target = image.groupValues[2].trim(),
                    )
                )
                i++
                continue
            }

            if (trimmed.startsWith(">")) {
                flushParagraph()
                val quoteLines = mutableListOf<String>()
                while (i < lines.size && lines[i].trimStart().startsWith(">")) {
                    val rawQuote = lines[i].trimStart().drop(1)
                    quoteLines.add(if (rawQuote.startsWith(" ")) rawQuote.drop(1) else rawQuote)
                    i++
                }
                out.add(GfmBlock.Blockquote(parse(quoteLines.joinToString("\n"))))
                continue
            }

            val ul = UNORDERED_LIST_REGEX.matchEntire(line)
            if (ul != null) {
                flushParagraph()
                val cols = countIndentColumns(ul.groupValues[1])
                out.add(
                    GfmBlock.ListItem(
                        marker = "\u2022",
                        indentLevel = cols / 2,
                        text = ul.groupValues[3],
                    )
                )
                i++
                continue
            }

            val ol = ORDERED_LIST_REGEX.matchEntire(line)
            if (ol != null) {
                flushParagraph()
                val cols = countIndentColumns(ol.groupValues[1])
                out.add(
                    GfmBlock.ListItem(
                        marker = "${ol.groupValues[2]}.",
                        indentLevel = cols / 2,
                        text = ol.groupValues[3],
                    )
                )
                i++
                continue
            }

            paragraphBuf.add(line)
            i++
        }

        flushParagraph()
        return out
    }

    private fun countIndentColumns(prefix: String): Int {
        var cols = 0
        for (ch in prefix) {
            cols += if (ch == '\t') 2 else 1
        }
        return cols
    }

    private fun splitTableRow(raw: String): List<String> {
        var trimmed = raw.trim()
        if (trimmed.startsWith("|")) trimmed = trimmed.drop(1)
        if (trimmed.endsWith("|")) trimmed = trimmed.dropLast(1)
        return trimmed.split('|').map { it.trim() }
    }

    private fun parseAlignments(delimiterLine: String): List<GfmTableAlignment> {
        return splitTableRow(delimiterLine).map { cell ->
            val left = cell.startsWith(":")
            val right = cell.endsWith(":")
            when {
                left && right -> GfmTableAlignment.CENTER
                right -> GfmTableAlignment.RIGHT
                else -> GfmTableAlignment.LEFT
            }
        }
    }
}

private val INLINE_MARKDOWN_TOKEN_REGEX = Regex(
    """(`[^`\r\n]+`|\*\*\*[^*\r\n]+\*\*\*|\*\*[^*\r\n]+\*\*|__[^_\r\n]+__|\*[^*\r\n]+\*|_[^_\r\n]+_|~~[^~\r\n]+~~|\[\[[^\]\r\n]+\]\]|\[[^\]\r\n]+\]\([^)\r\n]+\)|\[[^\]\r\n]+\.md\]|https?://\S+)"""
)

private fun buildInlineMarkdownAnnotatedString(
    text: String,
    sourcePath: String,
    notesMap: Map<String, String>,
    roster: HouseholdRoster?,
    primaryColor: Color,
    codeBg: Color,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
): AnnotatedString {
    val nonHashtagRanges = mutableListOf<Utf16Range>()
    val builder = AnnotatedString.Builder()
    var cursor = 0

    for (match in INLINE_MARKDOWN_TOKEN_REGEX.findAll(text)) {
        val mStart = match.range.first
        val mEnd = match.range.last + 1
        if (mStart < cursor) continue
        if (mStart > cursor) {
            builder.append(text.substring(cursor, mStart))
        }

        val token = match.value
        when {
            token.startsWith("`") && token.endsWith("`") && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val s = builder.length
                builder.append(inner)
                val e = builder.length
                builder.addStyle(
                    SpanStyle(fontFamily = FontFamily.Monospace, background = codeBg),
                    start = s,
                    end = e,
                )
                nonHashtagRanges.add(Utf16Range(s, e))
            }
            token.startsWith("***") && token.endsWith("***") && token.length >= 6 -> {
                val inner = token.substring(3, token.length - 3)
                val s = builder.length
                builder.append(inner)
                builder.addStyle(
                    SpanStyle(fontWeight = FontWeight.Bold, fontStyle = FontStyle.Italic),
                    start = s,
                    end = builder.length,
                )
            }
            (token.startsWith("**") && token.endsWith("**") || token.startsWith("__") && token.endsWith("__")) && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val s = builder.length
                builder.append(inner)
                builder.addStyle(SpanStyle(fontWeight = FontWeight.Bold), start = s, end = builder.length)
            }
            (token.startsWith("*") && token.endsWith("*") || token.startsWith("_") && token.endsWith("_")) && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val s = builder.length
                builder.append(inner)
                builder.addStyle(SpanStyle(fontStyle = FontStyle.Italic), start = s, end = builder.length)
            }
            token.startsWith("~~") && token.endsWith("~~") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val s = builder.length
                builder.append(inner)
                builder.addStyle(
                    SpanStyle(textDecoration = TextDecoration.LineThrough),
                    start = s,
                    end = builder.length,
                )
            }
            token.startsWith("[[") && token.endsWith("]]") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val pipe = inner.indexOf('|')
                val rawTarget = if (pipe >= 0) inner.substring(0, pipe).trim() else inner.trim()
                val label = if (pipe >= 0) {
                    inner.substring(pipe + 1).trim().ifEmpty { WorkspacePath.displayName(rawTarget) }
                } else {
                    WorkspacePath.displayName(rawTarget)
                }
                val resolved = resolveNoteLinkPath(rawTarget, sourcePath, notesMap.keys)
                val s = builder.length
                if (resolved != null) {
                    builder.pushLink(
                        LinkAnnotation.Clickable(
                            tag = "NOTE",
                            styles = TextLinkStyles(
                                style = SpanStyle(
                                    color = primaryColor,
                                    textDecoration = TextDecoration.Underline,
                                ),
                            ),
                        ) {
                            onOpenNote(resolved)
                        }
                    )
                    builder.append(label)
                    builder.pop()
                } else {
                    builder.append(label)
                }
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            token.startsWith("[") && token.contains("](") && token.endsWith(")") -> {
                val mid = token.indexOf("](")
                val rawLabel = token.substring(1, mid)
                val target = token.substring(mid + 2, token.length - 1).trim()
                val s = builder.length
                if (target.lowercase(Locale.ROOT).startsWith("household-member:")) {
                    val member = roster?.memberForReference(token)
                    val displayMention = if (member != null) "@${member.name}" else rawLabel
                    builder.append(displayMention)
                    builder.addStyle(
                        SpanStyle(color = primaryColor, fontWeight = FontWeight.Medium),
                        start = s,
                        end = builder.length,
                    )
                } else if (WorkspacePath.isExternalURL(target)) {
                    builder.pushLink(
                        LinkAnnotation.Clickable(
                            tag = "URL",
                            styles = TextLinkStyles(
                                style = SpanStyle(
                                    color = primaryColor,
                                    textDecoration = TextDecoration.Underline,
                                ),
                            ),
                        ) {
                            onOpenExternalUrl(target)
                        }
                    )
                    builder.append(rawLabel)
                    builder.pop()
                } else {
                    val resolved = resolveNoteLinkPath(target, sourcePath, notesMap.keys)
                    if (resolved != null) {
                        builder.pushLink(
                            LinkAnnotation.Clickable(
                                tag = "NOTE",
                                styles = TextLinkStyles(
                                    style = SpanStyle(
                                        color = primaryColor,
                                        textDecoration = TextDecoration.Underline,
                                    ),
                                ),
                            ) {
                                onOpenNote(resolved)
                            }
                        )
                        builder.append(rawLabel)
                        builder.pop()
                    } else {
                        builder.append(rawLabel)
                    }
                }
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            token.startsWith("[") && token.endsWith("]") && token.lowercase(Locale.ROOT).endsWith(".md]") -> {
                val rawTarget = token.substring(1, token.length - 1).trim()
                val label = WorkspacePath.displayName(rawTarget)
                val resolved = resolveNoteLinkPath(rawTarget, sourcePath, notesMap.keys)
                val s = builder.length
                if (resolved != null) {
                    builder.pushLink(
                        LinkAnnotation.Clickable(
                            tag = "NOTE",
                            styles = TextLinkStyles(
                                style = SpanStyle(
                                    color = primaryColor,
                                    textDecoration = TextDecoration.Underline,
                                ),
                            ),
                        ) {
                            onOpenNote(resolved)
                        }
                    )
                    builder.append(label)
                    builder.pop()
                } else {
                    builder.append(label)
                }
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            token.startsWith("http://", ignoreCase = true) || token.startsWith("https://", ignoreCase = true) -> {
                val s = builder.length
                builder.pushLink(
                    LinkAnnotation.Clickable(
                        tag = "URL",
                        styles = TextLinkStyles(
                            style = SpanStyle(
                                color = primaryColor,
                                textDecoration = TextDecoration.Underline,
                            ),
                        ),
                    ) {
                        onOpenExternalUrl(token)
                    }
                )
                builder.append(token)
                builder.pop()
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            else -> builder.append(token)
        }

        cursor = mEnd
    }

    if (cursor < text.length) {
        builder.append(text.substring(cursor))
    }

    // Apply authoritative hashtags ONLY via WorkspaceHashtags.spans(in:) from :core-domain.
    val plain = builder.toAnnotatedString().text
    val hashtagSpans = WorkspaceHashtags.spans(plain)
    for (span in hashtagSpans) {
        if (nonHashtagRanges.any { it.intersects(span.range) }) continue
        builder.addStyle(
            style = SpanStyle(color = primaryColor, fontWeight = FontWeight.Medium),
            start = span.range.start,
            end = span.range.endExclusive,
        )
        builder.addLink(
            clickable = LinkAnnotation.Clickable(tag = "TAG") {
                onOpenTag(span.tag)
            },
            start = span.range.start,
            end = span.range.endExclusive,
        )
    }

    return builder.toAnnotatedString()
}

private fun resolveNoteLinkPath(
    rawTarget: String,
    sourcePath: String,
    existingPaths: Set<String>,
): String? {
    val resolved = WorkspacePath.resolveLink(rawTarget, sourcePath) ?: return null
    existingPaths.firstOrNull { it.equals(resolved, ignoreCase = true) }?.let { return it }
    val stem = rawTarget.trim().removeSuffix(".md")
    return existingPaths.firstOrNull { WorkspacePath.fileStem(it).equals(stem, ignoreCase = true) }
}
