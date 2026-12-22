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
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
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
import io.f7z.spiti.domain.markdown.CodeFenceInput
import io.f7z.spiti.domain.markdown.EditableProse
import io.f7z.spiti.domain.markdown.MarkdownCard
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.MarkdownCardColor
import io.f7z.spiti.domain.markdown.MarkdownCards
import io.f7z.spiti.domain.markdown.MarkdownTable
import io.f7z.spiti.domain.markdown.MarkdownTableAlignment
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.NoteSegment
import io.f7z.spiti.domain.markdown.ProseSegment
import io.f7z.spiti.domain.markdown.SegmentedDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.markdown.SmartURLPaste
import io.f7z.spiti.domain.markdown.StandaloneImageSegment
import io.f7z.spiti.domain.markdown.Utf16Range
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.markdown.MarkdownFence
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.InlineWorkspaceBlock
import io.f7z.spiti.domain.views.ItemSortContext
import io.f7z.spiti.domain.views.SortSpec
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.PathMetadataField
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

private data class InlineViewInsertion(val body: String, val offset: Int)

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
    onCreateCompanion: (suspend (expectedParent: String, title: String, updateParent: (String) -> String) -> Boolean)? = null,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onImportAttachment: suspend (file: java.io.File, originalFilename: String, notePath: String) -> String?,
    localAssetFile: ((String) -> java.io.File?)? = null,
    onEditingModeChange: (Boolean) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit = {},
    onPresenceSelectionChange: (start: Int?, end: Int?) -> Unit = { _, _ -> },
    onDraftChange: (path: String, base: String, markdown: String) -> Unit,
    modifier: Modifier = Modifier,
    editorIdentity: String = notePath,
    initialMarkdown: String? = null,
    acknowledgedSource: String? = null,
    inlineActions: InlineNoteActions? = null,
    directorySort: SortSpec = SortSpec.DEFAULT_FOLDER,
    directorySortContext: ItemSortContext = ItemSortContext(),
) {
    key(state.activeGroupId, editorIdentity, state.editorGeneration) {
        SegmentedNoteEditorScreen(
            notePath = notePath,
            markdown = initialMarkdown ?: state.notesMap[notePath].orEmpty(),
            editorIdentity = editorIdentity,
            acknowledgedSource = acknowledgedSource,
            inlineWorkspace = state,
            inlineActions = inlineActions,
            directorySort = directorySort,
            directorySortContext = directorySortContext,
            isEditing = state.isEditingNote,
            isReadOnly = !state.canMutateGroupSettings,
            isPendingSync = notePath in state.pendingPaths,
            roster = state.roster,
            collaborators = state.collaborators,
            autoHidePropertyKeys = state.autoHidePropertyKeys,
            workspaceIndex = state.index,
            notesMap = state.notesMap,
            appearance = state.resolvedAppearance(notePath),
            assetRevision = state.assetRevision,
            readOnlyMetadataFields = state.readOnlyMetadataFields(notePath),
            onSaveNote = onSaveNote,
            onSaveLinkedNote = onSaveLinkedNote,
            onCreateCompanion = onCreateCompanion,
            readAssetBytes = readAssetBytes,
            onImportAttachment = onImportAttachment,
            localAssetFile = localAssetFile,
            onEditingModeChange = onEditingModeChange,
            onOpenNote = onOpenNote,
            onOpenTag = onOpenTag,
            onOpenPendingSubNote = onOpenPendingSubNote,
            onPresenceSelectionChange = onPresenceSelectionChange,
            onDraftChange = onDraftChange,
            modifier = modifier,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SegmentedNoteEditorScreen(
    notePath: String,
    markdown: String,
    isEditing: Boolean,
    isReadOnly: Boolean = false,
    isPendingSync: Boolean,
    roster: HouseholdRoster?,
    collaborators: List<PresenceInput>,
    autoHidePropertyKeys: List<String>,
    workspaceIndex: WorkspaceIndex,
    notesMap: Map<String, String>,
    appearance: AppearanceSettings = AppearanceSettings.DEFAULT,
    assetRevision: Int = 0,
    readOnlyMetadataFields: List<PathMetadataField> = emptyList(),
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    onCreateCompanion: (suspend (expectedParent: String, title: String, updateParent: (String) -> String) -> Boolean)? = null,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onImportAttachment: suspend (file: java.io.File, originalFilename: String, notePath: String) -> String?,
    localAssetFile: ((String) -> java.io.File?)? = null,
    onEditingModeChange: (Boolean) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit = {},
    onPresenceSelectionChange: (start: Int?, end: Int?) -> Unit = { _, _ -> },
    onDraftChange: (path: String, base: String, markdown: String) -> Unit = { path, _, source ->
        onSaveNote(path, source)
    },
    modifier: Modifier = Modifier,
    editorIdentity: String = notePath,
    acknowledgedSource: String? = null,
    inlineWorkspace: WorkspaceUiState? = null,
    inlineActions: InlineNoteActions? = null,
    directorySort: SortSpec = SortSpec.DEFAULT_FOLDER,
    directorySortContext: ItemSortContext = ItemSortContext(),
) {
    var pending by remember(editorIdentity) { mutableStateOf<String?>(null) }
    LaunchedEffect(markdown, acknowledgedSource) {
        if (pending == markdown || pending == acknowledgedSource) pending = null
    }
    val displayedSource = pending ?: markdown
    val doc = remember(displayedSource) { NoteDocument(displayedSource) }

    fun edit(source: String) {
        if (isReadOnly || source == (pending ?: markdown)) return
        pending = source
        onDraftChange(notePath, markdown, source)
    }

    val effectiveCollaborators = if (isReadOnly) emptyList() else collaborators

    val typography = remember(appearance) { buildSpitiTypography(appearance) }

    var propertiesExpanded by remember(editorIdentity, doc.isContact) {
        mutableStateOf(doc.isContact)
    }
    var showIconPicker by remember(editorIdentity) { mutableStateOf(false) }
    var showPropertiesSheet by remember(editorIdentity) { mutableStateOf(false) }
    var lightboxPayload by remember { mutableStateOf<PhotoLightboxPayload?>(null) }
    var mediaError by remember { mutableStateOf<String?>(null) }

    fun applyPropertyChange(change: NotePropertyChange) {
        edit(change.applyTo(displayedSource))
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

            LiveDocumentContent(
                notePath = notePath,
                editorIdentity = editorIdentity,
                doc = doc,
                inlineWorkspace = inlineWorkspace,
                inlineActions = inlineActions?.let { actions ->
                    actions.copy(toggle = { path, expected, line ->
                        val prior = pending
                        actions.toggle(path, expected, line).also { moved ->
                            if (moved != null && path == notePath && pending == prior) pending = null
                        }
                    })
                },
                directorySort = directorySort,
                directorySortContext = directorySortContext,
                readCurrentDocument = {
                    val source = pending ?: markdown
                    if (source == doc.source) doc else NoteDocument(source)
                },
                requestInitialFocus = isEditing,
                isReadOnly = isReadOnly,
                isPendingSync = isPendingSync,
                roster = roster,
                collaborators = effectiveCollaborators,
                autoHidePropertyKeys = autoHidePropertyKeys,
                workspaceIndex = workspaceIndex,
                notesMap = notesMap,
                assetRevision = assetRevision,
                propertiesExpanded = propertiesExpanded || doc.isContact,
                onExpandProperties = {
                    if (!isReadOnly) {
                        propertiesExpanded = true
                        showPropertiesSheet = true
                    }
                },
                onCollapseProperties = { propertiesExpanded = false },
                onOpenIconPicker = { showIconPicker = true },
                onPropertyChange = ::applyPropertyChange,
                onSourceChanged = ::edit,
                onSaveNote = onSaveNote,
                onSaveLinkedNote = onSaveLinkedNote,
                onCreateCompanion = onCreateCompanion?.let { create ->
                    { expectedParent, title, updateParent ->
                        create(expectedParent, title, updateParent).also { created ->
                            if (created && pending == expectedParent) pending = null
                        }
                    }
                },
                onMediaError = { mediaError = it },
                readAssetBytes = readAssetBytes,
                onImportAttachment = onImportAttachment,
                localAssetFile = localAssetFile,
                onOpenLightbox = { assetPath, alt ->
                    lightboxPayload = PhotoLightboxPayload(assetPath = assetPath, alt = alt)
                },
                onOpenNote = onOpenNote,
                onOpenTag = onOpenTag,
                onOpenPendingSubNote = onOpenPendingSubNote,
                onEditingModeChange = onEditingModeChange,
                onPresenceSelectionChange = onPresenceSelectionChange,
                modifier = Modifier.weight(1f),
            )
        }
    }

    if (showIconPicker && !isReadOnly) {
        NoteEmojiIconPickerDialog(
            currentIcon = doc.icon,
            onSelectIcon = { icon ->
                showIconPicker = false
                runCatching { applyPropertyChange(NotePropertyChange.SetIcon(icon)) }
            },
            onDismiss = { showIconPicker = false },
        )
    }

    if (showPropertiesSheet && !isReadOnly) {
        NotePropertiesSheet(
            document = doc,
            roster = roster,
            isReadOnly = isReadOnly,
            workspacePropertyKeys = workspaceIndex.allPropertyKeys,
            onPropertyChange = ::applyPropertyChange,
            onDismiss = { showPropertiesSheet = false },
            readOnlyMetadataFields = readOnlyMetadataFields,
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
private fun LiveDocumentContent(
    notePath: String,
    editorIdentity: String,
    doc: NoteDocument,
    readCurrentDocument: () -> NoteDocument,
    inlineWorkspace: WorkspaceUiState?,
    inlineActions: InlineNoteActions?,
    directorySort: SortSpec,
    directorySortContext: ItemSortContext,
    requestInitialFocus: Boolean,
    isReadOnly: Boolean,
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
    onSourceChanged: (String) -> Unit,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    onCreateCompanion: (suspend (expectedParent: String, title: String, updateParent: (String) -> String) -> Boolean)?,
    onMediaError: (String) -> Unit,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onImportAttachment: suspend (file: java.io.File, originalFilename: String, notePath: String) -> String?,
    localAssetFile: ((String) -> java.io.File?)? = null,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit,
    onEditingModeChange: (Boolean) -> Unit,
    onPresenceSelectionChange: (Int?, Int?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val scope = rememberCoroutineScope()
    val rosterLookup = remember(roster) { roster?.asRosterLookup() }

    var editingProse by remember(editorIdentity) { mutableStateOf<EditableProse?>(null) }
    var fieldValue by remember(editorIdentity) { mutableStateOf(TextFieldValue()) }
    var focusedItemId by remember(editorIdentity) { mutableStateOf<String?>(null) }
    var titleFocused by remember(editorIdentity) { mutableStateOf(false) }
    var widgetFocused by remember(editorIdentity) { mutableStateOf(false) }
    var requestedWidget by remember(editorIdentity) { mutableStateOf<Pair<Int, Int>?>(null) }
    var titleDraft by remember(editorIdentity) { mutableStateOf("") }
    var pendingViewInsertion by remember(editorIdentity) { mutableStateOf<InlineViewInsertion?>(null) }
    var inlineViewInsertionFailed by remember(editorIdentity) { mutableStateOf(false) }
    val activeProse = editingProse?.takeIf { !isReadOnly && it.range.endExclusive <= doc.body.length }
    val segmentCache = remember(editorIdentity) { arrayOfNulls<SegmentedDocument>(1) }
    val segmented = remember(doc.body, activeProse) {
        val parsed = SegmentedDocumentCodec.parse(
            markdown = doc.body,
            preservingIdsFrom = segmentCache[0]?.segments.orEmpty(),
            editableProse = activeProse,
        )
        segmentCache[0] = parsed
        parsed
    }
    val visibleSegments = remember(segmented, activeProse, isReadOnly) {
        segmented.editorSegments(activeProse?.id, gaps = !isReadOnly)
    }
    val displayTitle = segmented.title.ifBlank { WorkspacePath.displayName(notePath) }
    val titleFocus = remember(editorIdentity) { FocusRequester() }
    val listState = rememberLazyListState()

    var needsInitialTitleFocus by remember(editorIdentity) { mutableStateOf(requestInitialFocus) }

    val latestDocumentReader by rememberUpdatedState(readCurrentDocument)
    val latestReadOnly by rememberUpdatedState(isReadOnly)

    fun blurProse(): Utf16Range? {
        val prose = editingProse ?: return null
        editingProse = null
        if (latestReadOnly || !fieldValue.text.isBlank() || prose.range.isEmpty) return null
        val before = latestDocumentReader()
        if (prose.range.endExclusive > before.body.length ||
            prose.range.substring(before.body) != fieldValue.text
        ) return null
        onSourceChanged(before.replacingBody(before.body.removeRange(prose.range.start, prose.range.endExclusive)))
        return prose.range
    }

    fun focusProse(id: String, range: Utf16Range, atEnd: Boolean = true, offset: Int? = null) {
        if (isReadOnly) return
        val removed = blurProse()
        val adjusted = range.afterRemoval(removed)
        val before = latestDocumentReader()
        if (adjusted.endExclusive > before.body.length) return
        val snippet = adjusted.substring(before.body)
        focusedItemId = null
        editingProse = EditableProse(id, adjusted)
        val caret = offset?.coerceIn(0, snippet.length) ?: if (atEnd) snippet.length else 0
        fieldValue = TextFieldValue(snippet, TextRange(caret))
        onEditingModeChange(true)
    }

    fun reveal(key: String, index: Int, afterScroll: () -> Unit = {}) {
        if (listState.layoutInfo.visibleItemsInfo.any { it.key == key }) {
            afterScroll()
        } else {
            scope.launch {
                listState.scrollToItem(index)
                afterScroll()
            }
        }
    }

    fun moveFocus(from: Int, direction: Int, allowTrailing: Boolean = true): Boolean {
        val hasProperties = doc.hasDisplayableProperties || doc.isContact || propertiesExpanded
        val firstBlock = if (hasProperties) 2 else 1
        var index = from + direction
        while (index in visibleSegments.indices) {
            val visible = visibleSegments[index]
            when (val target = visible.segment) {
                is ProseSegment -> when (visible.widget) {
                    EditorWidget.Cards, is EditorWidget.InlineView -> Unit
                    EditorWidget.Table, EditorWidget.Links -> {
                        val removed = blurProse()
                        focusedItemId = null
                        requestedWidget = visible.range.afterRemoval(removed).start to direction
                        reveal(target.id, firstBlock + index)
                        return true
                    }
                    null -> {
                        focusProse(target.id, visible.range, atEnd = direction < 0)
                        reveal(target.id, firstBlock + index)
                        return true
                    }
                }
                is ChecklistSegment -> {
                    blurProse()
                    focusedItemId = if (direction > 0) target.items.first().id else target.items.last().id
                    reveal(target.id, firstBlock + index)
                    return true
                }
                is StandaloneImageSegment -> Unit
            }
            index += direction
        }
        if (direction < 0 && titleFocused.not()) {
            blurProse()
            reveal("note-header", 0) { titleFocus.requestFocus() }
            return true
        }
        if (direction > 0 && allowTrailing && visibleSegments.lastOrNull()?.isEditableProse != true) {
            focusProse("trailing-prose-field", Utf16Range.ofLength(doc.body.length, 0), atEnd = false)
            reveal("trailing-prose", firstBlock + visibleSegments.size)
            return true
        }
        return false
    }

    fun finish() {
        blurProse()
        focusManager.clearFocus()
        keyboard?.hide()
        focusedItemId = null
        widgetFocused = false
        requestedWidget = null
        editingProse = null
        onEditingModeChange(false)
    }

    // Reading and accessibility children can mutate the document outside the active
    // field. Reparse after those actions instead of projecting a stale source range.
    fun editBody(body: String) {
        editingProse = null
        onSourceChanged(doc.replacingBody(body))
    }

    fun editProse(next: TextFieldValue) {
        val prose = editingProse ?: return
        val before = latestDocumentReader()
        if (latestReadOnly || prose.range.endExclusive > before.body.length) return
        val oldValue = fieldValue
        fieldValue = next
        if (oldValue.text == next.text) return
        val eol = if ("\r\n" in before.body) "\r\n" else "\n"
        val insertingGap = prose.id.startsWith(PROSE_GAP_PREFIX) && prose.range.isEmpty
        if (insertingGap && next.text.isBlank()) return
        val prior = if (insertingGap) before.body.substring(0, prose.range.start) else before.body
        val prefix = when {
            insertingGap -> paragraphBreakAfter(prior, eol)
            !prose.range.isEmpty || prose.range.start != before.body.length -> ""
            before.body.isEmpty() || before.body.endsWith(eol + eol) -> ""
            before.body.endsWith(eol) -> eol
            else -> eol + eol
        }
        val suffix = if (insertingGap) paragraphBreakAfter(next.text, eol) else ""
        val (body, nextProse) = prose.replacing(before.body, prefix + next.text + suffix)
        val promoted = if (prefix.isEmpty() && !insertingGap) {
            before.promotingLeadingInlineProperty(
                newBody = body,
                previousBody = before.body,
                isContact = before.isContact,
                roster = rosterLookup,
            )
        } else {
            null
        }
        if (promoted != null) {
            val promotedBody = NoteDocument(promoted.source).body
            val removed = body.length - promotedBody.length
            val remaining = (next.text.length - removed).coerceAtLeast(0)
            val range = Utf16Range.ofLength(nextProse.range.start.coerceAtMost(promotedBody.length), remaining)
            if (range.endExclusive <= promotedBody.length) {
                val caret = (next.selection.end - removed).coerceIn(0, remaining)
                editingProse = nextProse.copy(range = range)
                fieldValue = TextFieldValue(range.substring(promotedBody), TextRange(caret))
            } else {
                editingProse = null
                focusManager.clearFocus()
            }
            onSourceChanged(promoted.source)
        } else {
            editingProse = nextProse.copy(
                range = Utf16Range(nextProse.range.start + prefix.length, nextProse.range.endExclusive - suffix.length),
            )
            onSourceChanged(before.replacingBody(body))
        }
    }

    val photoPicker = rememberPhotoAttachmentPicker(
        notePath = notePath,
        onFileReady = { file, originalFilename ->
            scope.launch {
                try {
                    if (latestReadOnly) return@launch
                    val markdownSnippet = onImportAttachment(file, originalFilename, notePath)
                    if (markdownSnippet == null) {
                        onMediaError("Couldn't save attachment.")
                        return@launch
                    }
                    if (!latestReadOnly) {
                        if (editingProse != null) {
                            editProse(MarkdownFormattingActions.insertSnippet(fieldValue, "\n\n$markdownSnippet\n"))
                            focusManager.clearFocus()
                        } else {
                            val current = latestDocumentReader()
                            val separator = if (current.body.endsWith("\n\n")) "" else "\n\n"
                            onSourceChanged(current.replacingBody(current.body + separator + markdownSnippet + "\n"))
                        }
                    }
                } finally {
                    file.delete()
                }
            }
        },
        onError = onMediaError,
    )

    val latestPresence by rememberUpdatedState(onPresenceSelectionChange)
    LaunchedEffect(activeProse, fieldValue.selection) {
        if (activeProse == null) latestPresence(null, null)
        else latestPresence(
            activeProse.range.start + fieldValue.selection.min,
            activeProse.range.start + fieldValue.selection.max,
        )
    }
    DisposableEffect(editorIdentity) { onDispose { latestPresence(null, null) } }

    val childCards = remember(notePath, doc.body, workspaceIndex, directorySort, directorySortContext) {
        workspaceIndex.directoryCards(notePath, doc.body, directorySort, directorySortContext)
    }

    Column(modifier = modifier.fillMaxSize().imePadding()) {
        LazyColumn(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .testTag("note-reader-list"),
            state = listState,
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
                            allowsEditing = !isReadOnly,
                            showPlaceholderWhenUnset = false,
                            onClick = onOpenIconPicker,
                        )
                        if (isReadOnly) {
                            Text(
                                text = displayTitle,
                                style = MaterialTheme.typography.headlineMedium,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f).testTag("note-reading-title"),
                            )
                        } else {
                            LaunchedEffect(needsInitialTitleFocus) {
                                if (needsInitialTitleFocus) {
                                    titleFocus.requestFocus()
                                    needsInitialTitleFocus = false
                                }
                            }
                            BasicTextField(
                                value = if (titleFocused) titleDraft else segmented.title,
                                onValueChange = { next ->
                                    titleDraft = next
                                    onSourceChanged(SegmentedDocumentCodec.updatingLeadingTitle(readCurrentDocument().source, next))
                                },
                                singleLine = true,
                                textStyle = MaterialTheme.typography.headlineMedium.copy(
                                    color = MaterialTheme.colorScheme.onSurface,
                                    fontWeight = FontWeight.Bold,
                                ),
                                cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                                decorationBox = { inner ->
                                    Box {
                                        if (!titleFocused && segmented.title.isBlank()) {
                                            Text(displayTitle, style = MaterialTheme.typography.headlineMedium)
                                        }
                                        inner()
                                    }
                                },
                                modifier = Modifier.weight(1f).testTag("note-reading-title")
                                    .focusRequester(titleFocus)
                                    .onPreviewKeyEvent { event ->
                                        event.type == KeyEventType.KeyDown && event.key == Key.DirectionDown &&
                                            !event.isShiftPressed && moveFocus(-1, 1)
                                    }
                                    .onFocusChanged {
                                        if (it.isFocused && !titleFocused) {
                                            titleDraft = segmented.title
                                            blurProse()
                                            focusedItemId = null
                                            onEditingModeChange(true)
                                        }
                                        titleFocused = it.isFocused
                                    },
                            )
                        }
                    }

                    if (isPendingSync) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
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

            if (doc.hasDisplayableProperties || doc.isContact || propertiesExpanded) {
                item(key = "note-properties") {
                    if (doc.isContact || (propertiesExpanded && !isReadOnly)) {
                        InlinePropertiesPanel(
                            document = doc,
                            roster = roster,
                            isReadOnly = isReadOnly,
                            workspacePropertyKeys = workspaceIndex.allPropertyKeys,
                            onPropertyChange = onPropertyChange,
                            onCollapse = if (doc.isContact) null else onCollapseProperties,
                        )
                    } else {
                        NotePropertiesSummaryHeader(
                            document = doc,
                            roster = roster,
                            autoHideKeys = autoHidePropertyKeys,
                            isReadOnly = isReadOnly,
                            onExpand = onExpandProperties,
                        )
                    }
                }
            }

            if (segmented.segments.isEmpty() && isReadOnly) {
                item(key = "note-empty") {
                    Text(
                        text = "This note has no body content.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            } else {
                itemsIndexed(
                    items = visibleSegments,
                    key = { _, visible -> visible.segment.id },
                ) { index, visible ->
                    when (val segment = visible.segment) {
                        is ProseSegment -> {
                            val segmentRange = visible.range
                            val segmentCollaborators = remember(collaborators, segmentRange) {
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
                            if (activeProse?.id == segment.id) {
                                LiveProseField(
                                    id = segment.id,
                                    value = fieldValue,
                                    onValueChange = { next ->
                                        val range = Utf16Range(fieldValue.selection.min, fieldValue.selection.max)
                                        val typed = next.text.getOrNull(range.start)?.takeIf {
                                            (it == '`' || it == '~' || it == '\n') &&
                                                next.selection.start == range.start + 1 &&
                                                next.text.length == fieldValue.text.length - range.length + 1 &&
                                                next.text.removeRange(range.start, range.start + 1) ==
                                                    fieldValue.text.removeRange(range.start, range.endExclusive)
                                        }
                                        val codeEdit = typed?.let { CodeFenceInput.typed(fieldValue.text, range, it) }
                                        val decision = if (codeEdit == null) {
                                            SmartUrlPasteHelper.detectFromSplice(fieldValue, next)
                                        } else {
                                            null
                                        }
                                        val pasteEdit = when (decision) {
                                            is SmartURLPaste.PasteDecision.WrapSelection -> decision.edit
                                            is SmartURLPaste.PasteDecision.InsertBareURL -> decision.edit
                                            else -> null
                                        }
                                        val edit = codeEdit ?: pasteEdit
                                        editProse(if (edit != null) {
                                            MarkdownFormattingActions.applyMarkdownEdit(fieldValue, edit)
                                        } else {
                                            next
                                        })
                                        if (decision is SmartURLPaste.PasteDecision.InsertBareURL &&
                                            SmartURLPaste.isPublicFetchableUrl(decision.url)
                                        ) {
                                            scope.launch {
                                                val title = UrlTitleFetcher.fetchTitle(decision.url) ?: return@launch
                                                if (editingProse?.id != segment.id) return@launch
                                                val current = fieldValue
                                                val selection = Utf16Range(current.selection.min, current.selection.max)
                                                val upgrade = SmartURLPaste.upgradeBareUrlEdit(
                                                    currentText = current.text,
                                                    originalUrl = decision.url,
                                                    preferredRange = decision.urlRange,
                                                    title = title,
                                                    currentSelection = selection,
                                                ) ?: return@launch
                                                editProse(MarkdownFormattingActions.applyMarkdownEdit(current, upgrade))
                                            }
                                        }
                                    },
                                    onMove = { direction ->
                                        val range = Utf16Range(fieldValue.selection.min, fieldValue.selection.max)
                                        val edit = if (direction > 0) CodeFenceInput.exitBottom(fieldValue.text, range) else null
                                        if (edit != null) {
                                            editProse(MarkdownFormattingActions.applyMarkdownEdit(fieldValue, edit))
                                            true
                                        } else {
                                            moveFocus(index, direction)
                                        }
                                    },
                                    onRightAtEnd = {
                                        visibleSegments.getOrNull(index + 1)?.widget == EditorWidget.Links && moveFocus(index, 1)
                                    },
                                    onDeleteEmpty = { direction ->
                                        val moved = moveFocus(index, direction, allowTrailing = false) ||
                                            (direction > 0 && moveFocus(index, -1))
                                        if (!moved) blurProse()
                                        true
                                    },
                                    onDeleteIndent = {
                                        val range = Utf16Range(fieldValue.selection.min, fieldValue.selection.max)
                                        val edit = CodeFenceInput.eraseSoftIndent(fieldValue.text, range)
                                        edit?.let { editProse(MarkdownFormattingActions.applyMarkdownEdit(fieldValue, it)) }
                                        edit != null
                                    },
                                    onTab = { outdent ->
                                        val range = Utf16Range(fieldValue.selection.min, fieldValue.selection.max)
                                        val edit = CodeFenceInput.tab(fieldValue.text, range, outdent)
                                        if (edit != null) {
                                            editProse(MarkdownFormattingActions.applyMarkdownEdit(fieldValue, edit))
                                            true
                                        } else {
                                            false
                                        }
                                    },
                                    collaborators = segmentCollaborators,
                                    onBlur = {
                                        if (editingProse?.id == segment.id) blurProse()
                                    },
                                )
                            } else if (visible.widget is EditorWidget.InlineView && inlineWorkspace != null && inlineActions != null) {
                                InlineWorkspaceViewCard(
                                    block = visible.widget.block,
                                    rawSource = segment.markdown,
                                    hostPath = notePath,
                                    state = inlineWorkspace,
                                    actions = inlineActions,
                                    onOpenNote = onOpenNote,
                                    onEditSource = if (isReadOnly) null else {
                                        { focusProse(segment.id, segmentRange) }
                                    },
                                )
                            } else if (visible.range.isEmpty) {
                                Text(
                                    text = "Write here",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    style = MaterialTheme.typography.bodyLarge,
                                    modifier = Modifier.fillMaxWidth().clickable { focusProse(segment.id, segmentRange) }
                                        .testTag("widget-prose-gap"),
                                )
                            } else {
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
                                    onEdit = if (!isReadOnly && visible.isEditableProse) {
                                        { focusProse(segment.id, segmentRange) }
                                    } else {
                                        null
                                    },
                                    onEditAt = if (!isReadOnly && visible.isEditableProse) {
                                        { offset -> focusProse(segment.id, segmentRange, offset = offset) }
                                    } else {
                                        null
                                    },
                                    isArchivedNote = { path -> workspaceIndex.entry(path)?.isArchived == true },
                                    onReplaceBlock = if (!isReadOnly) {
                                        { tableRange, replacement ->
                                            val start = segmentRange.start + tableRange.start
                                            val end = segmentRange.start + tableRange.endExclusive
                                            editBody(doc.body.replaceRange(start, end, replacement))
                                        }
                                    } else {
                                        null
                                    },
                                    onCreateCompanion = if (!isReadOnly && segmentRange != null) {
                                        onCreateCompanion?.let { create ->
                                            { range, title, writeLink ->
                                                val start = segmentRange.start + range.start
                                                val end = segmentRange.start + range.endExclusive
                                                create(doc.source, title) { relativePath ->
                                                    doc.replacingBody(doc.body.replaceRange(start, end, writeLink(relativePath)))
                                                }
                                            }
                                        }
                                    } else null,
                                    widgetFocusDirection = requestedWidget?.takeIf {
                                        visible.widget != null && it.first == segmentRange.start
                                    }?.second,
                                    onWidgetFocusConsumed = { requestedWidget = null },
                                    onMoveOutsideWidget = if (isReadOnly) null else { direction -> moveFocus(index, direction) },
                                    onWidgetFocus = { focused ->
                                        widgetFocused = focused
                                        if (focused) {
                                            focusedItemId = null
                                            onEditingModeChange(true)
                                        }
                                    },
                                )
                            }
                        }
                        is ChecklistSegment -> {
                            ChecklistSection(
                                segment = segment,
                                segmentIndex = visible.sourceIndex,
                                parentPath = notePath,
                                parentDocument = doc,
                                persistedDocument = segmented,
                                isReadOnly = isReadOnly,
                                notesMap = notesMap,
                                workspaceIndex = workspaceIndex,
                                roster = roster,
                                focusedItemId = focusedItemId,
                                onFocusItem = {
                                    if (it != null) {
                                        blurProse()
                                        onEditingModeChange(true)
                                    }
                                    focusedItemId = it
                                },
                                onMoveOutsideSegment = { direction -> moveFocus(index, direction) },
                                onBodyChanged = ::editBody,
                                onToggleChecklist = inlineActions?.toggleEditor,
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
                                localAssetFile = localAssetFile,
                            )
                        }
                    }
                }
            }

            if (!isReadOnly && visibleSegments.lastOrNull()?.isEditableProse != true) {
                item(key = "trailing-prose") {
                    Text(
                        text = "Write here",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyLarge,
                        modifier = Modifier.fillMaxWidth().clickable {
                            focusProse("trailing-prose-field", Utf16Range.ofLength(doc.body.length, 0))
                        }.testTag("empty-note-edit-button"),
                    )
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
        if (activeProse != null) {
            val caret = fieldValue.selection.min.coerceIn(0, fieldValue.text.length)
            val trigger = remember(fieldValue.text, caret) {
                AutocompleteTrigger.detect(fieldValue.text, caret)
            }
            if (trigger != null) {
                val suggestions = remember(trigger, roster, workspaceIndex, notePath) {
                    EditorAutocompleteProvider.buildItems(trigger, roster, workspaceIndex, notePath)
                }
                if (suggestions.isNotEmpty()) {
                    EditorAutocompletePopover(
                        trigger = trigger,
                        items = suggestions,
                        onSelect = { editProse(EditorAutocompleteProvider.applySelection(fieldValue, trigger, it)) },
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                    )
                }
            }
            EditorFormattingToolbar(
                value = fieldValue,
                onApplyValue = ::editProse,
                onInsertPhoto = { photoPicker.openPicker() },
                onInsertView = if (inlineWorkspace != null && !isReadOnly) {
                    {
                        inlineViewInsertionFailed = false
                        pendingViewInsertion = InlineViewInsertion(
                            latestDocumentReader().body,
                            activeProse.range.start + fieldValue.selection.end,
                        )
                    }
                } else null,
                onDone = ::finish,
            )
        } else if (!isReadOnly && (titleFocused || widgetFocused || focusedItemId != null)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = ::finish, modifier = Modifier.testTag("toolbar-done")) {
                    Text("Done")
                }
            }
        }
    }
    if (inlineViewInsertionFailed) {
        Text("The note changed. Open the View picker again.", color = MaterialTheme.colorScheme.error)
    }
    val insertion = pendingViewInsertion
    if (insertion != null && inlineWorkspace != null && !isReadOnly) {
        InsertInlineWorkspaceBlockDialog(
            state = inlineWorkspace,
            onInsert = insert@{ block ->
                pendingViewInsertion = null
                val current = latestDocumentReader()
                if (current.body != insertion.body || insertion.offset !in 0..current.body.length) {
                    inlineViewInsertionFailed = true
                    return@insert
                }
                val eol = if ("\r\n" in current.body) "\r\n" else "\n"
                val at = insertion.offset
                val before = current.body.substring(0, at)
                val after = current.body.substring(at)
                val prefix = if (before.isEmpty()) "" else paragraphBreakAfter(before, eol)
                val suffix = when {
                    after.startsWith(eol + eol) -> ""
                    after.startsWith(eol) || after.isEmpty() -> eol
                    else -> eol + eol
                }
                finish()
                onSourceChanged(current.replacingBody(before + prefix + block.replace("\n", eol) + suffix + after))
            },
            onDismiss = { pendingViewInsertion = null },
        )
    }

}

private fun Utf16Range.afterRemoval(removed: Utf16Range?): Utf16Range {
    if (removed == null) return this
    fun rebase(offset: Int): Int = offset - (offset - removed.start).coerceIn(0, removed.length)
    return Utf16Range(rebase(start), rebase(endExclusive))
}

@Composable
private fun LiveProseField(
    id: String,
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    onMove: (direction: Int) -> Boolean,
    onRightAtEnd: () -> Boolean,
    onDeleteEmpty: (direction: Int) -> Boolean,
    onDeleteIndent: () -> Boolean,
    onTab: (outdent: Boolean) -> Boolean,
    collaborators: List<PresenceInput>,
    onBlur: () -> Unit,
) {
    val focus = remember(id) { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    var wasFocused by remember(id) { mutableStateOf(false) }
    var layout by remember(id) { mutableStateOf<TextLayoutResult?>(null) }
    LaunchedEffect(id) {
        focus.requestFocus()
        keyboard?.show()
    }
    val scheme = MaterialTheme.colorScheme
    val styling = remember(value.text, value.selection, scheme) {
        EditorTextStyle(value.text, value.selection, scheme)
    }
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
        visualTransformation = styling,
        onTextLayout = { layout = it },
        decorationBox = { inner ->
            Box {
                if (value.text.isEmpty()) {
                    Text("Write here", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                inner()
            }
        },
        modifier = Modifier.fillMaxWidth()
            .focusRequester(focus)
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                if (event.key == Key.Tab) return@onPreviewKeyEvent onTab(event.isShiftPressed)
                if (event.isShiftPressed || value.composition != null || value.selection.min != value.selection.max) {
                    return@onPreviewKeyEvent false
                }
                val caret = value.selection.min
                val textLayout = layout
                val displayedCaret = styling.displayOffset(caret)
                val line = textLayout?.getLineForOffset(displayedCaret.coerceIn(0, textLayout.layoutInput.text.length))
                when (event.key) {
                    Key.DirectionUp -> line == 0 && onMove(-1)
                    Key.DirectionDown -> line != null && line == (textLayout?.lineCount ?: 0) - 1 && onMove(1)
                    Key.DirectionRight -> caret == value.text.length &&
                        !event.isAltPressed && !event.isCtrlPressed && !event.isMetaPressed && onRightAtEnd()
                    Key.Backspace -> when {
                        caret == 0 && value.text.isBlank() -> onDeleteEmpty(-1)
                        caret > 0 -> onDeleteIndent()
                        else -> false
                    }
                    Key.Delete -> value.text.isEmpty() && onDeleteEmpty(1)
                    else -> false
                }
            }
            .onFocusChanged {
                val blurred = wasFocused && !it.isFocused
                wasFocused = it.isFocused
                if (blurred) onBlur()
            }
            .drawBehind {
                layout?.let {
                    val displayed = collaborators.map { peer ->
                        peer.copy(
                            selectionStart = peer.selectionStart?.coerceIn(0, value.text.length)?.let(styling::displayOffset),
                            selectionEnd = peer.selectionEnd?.coerceIn(0, value.text.length)?.let(styling::displayOffset),
                        )
                    }
                    drawCollaboratorIndicators(it, it.layoutInput.text.length, displayed)
                }
            }
            .testTag("note-editor-field"),
    )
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
    onPromoteAndSave: (PromotedSubNoteResult, (Boolean) -> Unit) -> Unit,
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
    var promoting by remember(pending) { mutableStateOf(false) }

    val latestNotesMap by rememberUpdatedState(notesMap)
    val latestExistingPaths by rememberUpdatedState(existingPaths)
    val latestParentMarkdown by rememberUpdatedState(parentMarkdown)
    val latestRoster by rememberUpdatedState(roster)
    val promoteAndSave = remember(pending) { onPromoteAndSave }
    val saveChildNote = remember(pending) { onSaveChildNote }

    fun persistIfNonTrivial(nextText: String, onSaved: () -> Unit = {}) {
        if (promoting) return
        val trimmed = nextText.trim()
        val initialTrimmed = pending.initialBody.trim()
        if (trimmed.isEmpty() || trimmed == initialTrimmed || nextText == lastPersistedBody) {
            onSaved()
            return
        }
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
            val saveChild = saveChildNote
            if (saveChild != null) {
                saveChild(existingPath, updatedChild)
            } else {
                promoteAndSave(
                    PromotedSubNoteResult(
                        parentPath = pending.parentPath,
                        parentMarkdown = latestParentMarkdown,
                        expectedParentMarkdown = latestParentMarkdown,
                        childPath = existingPath,
                        childMarkdown = updatedChild,
                    ),
                ) {}
            }
            onSaved()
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
        promoting = true
        promoteAndSave(promoted) { saved ->
            promoting = false
            if (saved) {
                promotedPath = targetPath
                promotedChildMarkdown = promoted.childMarkdown
                lastPersistedBody = nextText
                if (bodyDraft.text != nextText) persistIfNonTrivial(bodyDraft.text, onSaved) else onSaved()
            }
        }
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
                onClick = { persistIfNonTrivial(bodyDraft.text, onCancel) },
                enabled = !promoting,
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

private fun openWorkspaceUri(target: String, openUri: (String) -> Unit) {
    val url = target.trim()
    if (!WorkspacePath.isExternalURL(url)) return
    when (url.substringBefore(':').lowercase()) {
        "about", "blob", "data", "file", "javascript" -> return
    }
    runCatching { openUri(url) }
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
    onEdit: (() -> Unit)? = null,
    onEditAt: ((Int) -> Unit)? = null,
    isArchivedNote: (String) -> Boolean = { false },
    onReplaceBlock: ((Utf16Range, String) -> Unit)? = null,
    onCreateCompanion: (suspend (Utf16Range, String, (String) -> String) -> Boolean)? = null,
    onWidgetFocus: (Boolean) -> Unit = {},
    widgetFocusDirection: Int? = null,
    onWidgetFocusConsumed: () -> Unit = {},
    onMoveOutsideWidget: ((Int) -> Boolean)? = null,
    modifier: Modifier = Modifier,
) {
    val notePaths = remember(notesMap.keys) { WorkspacePath.Catalog(notesMap.keys) }
    val blocks = remember(markdown) { GfmReadParser.parse(markdown) }
    val uriHandler = LocalUriHandler.current

    val content: @Composable () -> Unit = {
        val latestEdit by rememberUpdatedState(onEdit)
        val editModifier = if (onEdit == null) Modifier else Modifier
            .editOnUnclaimedTap { latestEdit?.invoke() }
            .semantics { onClick(label = "Edit prose") { onEdit(); true } }
        Column(
            modifier = modifier.fillMaxWidth().then(editModifier)
                .testTag("markdown-read-content"),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            blocks.forEach { block ->
                RenderGfmBlock(
                    block = block,
                    sourcePath = sourcePath,
                    notesMap = notesMap,
                    notePaths = notePaths,
                    roster = roster,
                    assetRevision = assetRevision,
                    readAssetBytes = readAssetBytes,
                    onOpenLightbox = onOpenLightbox,
                    onOpenNote = onOpenNote,
                    onOpenTag = onOpenTag,
                    onOpenExternalUrl = { url -> openWorkspaceUri(url, uriHandler::openUri) },
                    collaborators = collaborators,
                    onEditAt = onEditAt,
                    isArchivedNote = isArchivedNote,
                    onReplaceBlock = onReplaceBlock,
                    onCreateCompanion = onCreateCompanion,
                    onWidgetFocus = onWidgetFocus,
                    widgetFocusDirection = widgetFocusDirection,
                    onWidgetFocusConsumed = onWidgetFocusConsumed,
                    onMoveOutsideWidget = onMoveOutsideWidget,
                )
            }
        }
    }
    if (onEdit == null && onReplaceBlock == null) SelectionContainer { content() } else content()
}

@Composable
private fun RenderGfmBlock(
    block: GfmBlock,
    sourcePath: String,
    notesMap: Map<String, String>,
    notePaths: WorkspacePath.Catalog,
    roster: HouseholdRoster?,
    assetRevision: Int,
    readAssetBytes: (assetPath: String) -> ByteArray?,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    collaborators: List<PresenceInput>,
    onEditAt: ((Int) -> Unit)? = null,
    isArchivedNote: (String) -> Boolean = { false },
    onReplaceBlock: ((Utf16Range, String) -> Unit)? = null,
    onCreateCompanion: (suspend (Utf16Range, String, (String) -> String) -> Boolean)? = null,
    onWidgetFocus: (Boolean) -> Unit = {},
    widgetFocusDirection: Int? = null,
    onWidgetFocusConsumed: () -> Unit = {},
    onMoveOutsideWidget: ((Int) -> Boolean)? = null,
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
                notePaths = notePaths,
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
                notePaths = notePaths,
                roster = roster,
                onOpenNote = onOpenNote,
                onOpenTag = onOpenTag,
                onOpenExternalUrl = onOpenExternalUrl,
                onEditAt = onEditAt?.let { edit ->
                    { offset -> edit(block.offset + offset + if (block.crlf) block.text.take(offset).count { it == '\n' } else 0) }
                },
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
                            notePaths = notePaths,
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
        is GfmBlock.Cards -> LinkedCards(
            spec = block.spec,
            markdown = block.code,
            sourcePath = sourcePath,
            notesMap = notesMap,
            notePaths = notePaths,
            onOpenNote = onOpenNote,
            onOpenExternalUrl = onOpenExternalUrl,
            onReplace = onReplaceBlock?.let { replace ->
                { source -> replace(block.range, source) }
            },
        )
        is GfmBlock.CodeBlock -> {
            val scheme = MaterialTheme.colorScheme
            val snippet = remember(block.code, scheme) { highlightCode(block.code, scheme) }
            val clipboard = LocalClipboardManager.current
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainer,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = block.language.orEmpty(),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        IconButton(onClick = { clipboard.setText(AnnotatedString(block.code)) }) {
                            Icon(Icons.Default.ContentCopy, contentDescription = "Copy code")
                        }
                    }
                    Text(
                        text = snippet,
                        style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                    )
                }
            }
        }
        is GfmBlock.LinkList -> LinkedNoteRows(
            rows = block.rows,
            newline = block.newline,
            notesMap = notesMap,
            sourcePath = sourcePath,
            resolveNote = { notePaths.linkedNote(it, sourcePath) },
            isArchivedNote = isArchivedNote,
            onOpenNote = onOpenNote,
            onOpenExternalUrl = onOpenExternalUrl,
            onCreateCompanion = onCreateCompanion?.let { create ->
                { title, writeLink -> create(block.range, title, writeLink) }
            },
            onReplace = onReplaceBlock?.let { replace ->
                { source -> replace(block.range, source) }
            },
            focusDirection = widgetFocusDirection,
            onFocusConsumed = onWidgetFocusConsumed,
            onMoveOutside = onMoveOutsideWidget,
        )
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
                    notePaths = notePaths,
                    roster = roster,
                    onOpenNote = onOpenNote,
                    onOpenTag = onOpenTag,
                    onOpenExternalUrl = onOpenExternalUrl,
                    modifier = Modifier.weight(1f),
                )
            }
        }
        is GfmBlock.Table -> LiveTable(
            table = block.table,
            sourcePath = sourcePath,
            notePaths = notePaths,
            roster = roster,
            onOpenNote = onOpenNote,
            onOpenTag = onOpenTag,
            onOpenExternalUrl = onOpenExternalUrl,
            onReplace = onReplaceBlock?.let { replace ->
                { source -> replace(block.range, source) }
            },
            onFocusChange = onWidgetFocus,
            focusDirection = widgetFocusDirection,
            onFocusConsumed = onWidgetFocusConsumed,
            onMoveOutside = onMoveOutsideWidget,
        )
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

private fun MarkdownCardColor.asColor(): Color = Color(red, green, blue, alpha)

private fun Color.contrastingText(): Color = if (luminance() <= 0.179f) Color.White else Color.Black

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LinkedCards(
    spec: MarkdownCards,
    markdown: String,
    sourcePath: String,
    notesMap: Map<String, String>,
    notePaths: WorkspacePath.Catalog,
    onOpenNote: (String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    onReplace: ((String) -> Unit)?,
) {
    var showsEditor by remember { mutableStateOf(false) }
    val columnCount = if (LocalDensity.current.fontScale >= 1.5f) 1 else 2
    FlowRow(
        modifier = Modifier.fillMaxWidth().testTag("markdown-cards"),
        maxItemsInEachRow = columnCount,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        spec.items.forEachIndexed { index, item ->
            val linkedPath = remember(item.target, sourcePath, notePaths) {
                notePaths.linkedNote(item.target, sourcePath)
            }
            val linkedSource = linkedPath?.let(notesMap::get)
            val note = remember(linkedSource) { linkedSource?.let(::NoteDocument) }
            val external = WorkspacePath.isExternalURL(item.target)
            val title = item.label ?: note?.title ?: WorkspacePath.displayName(item.target)
            val subtitle = item.subtitle ?: note?.propertyValue("short-description")
                ?: note?.propertyValue("description")
            val surface = MaterialTheme.colorScheme.surfaceContainer
            val fill = spec.colorAt(index)?.asColor()?.compositeOver(surface)
            val foreground = fill?.contrastingText() ?: MaterialTheme.colorScheme.onSurface
            val open: (() -> Unit)? = when {
                external -> { { onOpenExternalUrl(item.target) } }
                linkedPath != null -> { { onOpenNote(linkedPath) } }
                else -> null
            }
            Card(
                colors = CardDefaults.cardColors(containerColor = fill ?: surface, contentColor = foreground),
                modifier = Modifier.weight(1f)
                    .then(if (open == null) Modifier else Modifier.clickable(onClick = open))
                    .testTag("markdown-card-$index"),
            ) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    note?.icon?.takeUnless { WorkspaceMedia.isImagePath(it) }?.let {
                        Text(it, style = MaterialTheme.typography.titleMedium)
                    }
                    Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    if (!subtitle.isNullOrBlank()) {
                        Text(subtitle, style = MaterialTheme.typography.bodySmall, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
    if (onReplace != null) {
        TextButton(
            onClick = { showsEditor = true },
            modifier = Modifier.testTag("cards-edit-button"),
        ) {
            Text("Edit cards")
        }
        if (showsEditor) {
            CardsEditorSheet(
                spec = spec,
                onSave = {
                    onReplace(spec.replacingItems(markdown, it))
                    showsEditor = false
                },
                onDismiss = { showsEditor = false },
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CardsEditorSheet(
    spec: MarkdownCards,
    onSave: (List<MarkdownCard>) -> Unit,
    onDismiss: () -> Unit,
) {
    var cards by remember { mutableStateOf(spec.items) }
    fun update(index: Int, card: MarkdownCard) {
        cards = cards.toMutableList().apply { set(index, card) }
    }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        LazyColumn(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("Cards", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                    TextButton(
                        enabled = cards.isNotEmpty() && cards.all { it.target.isNotBlank() },
                        onClick = { onSave(cards) },
                        modifier = Modifier.testTag("cards-save-button"),
                    ) { Text("Save") }
                }
            }
            itemsIndexed(cards) { index, card ->
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(
                        value = card.target,
                        onValueChange = { update(index, card.copy(target = it)) },
                        label = { Text("Link") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedTextField(
                        value = card.label.orEmpty(),
                        onValueChange = { update(index, card.copy(label = it.ifBlank { null })) },
                        label = { Text("Title") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth().testTag("card-title-editor-$index"),
                    )
                    OutlinedTextField(
                        value = card.subtitle.orEmpty(),
                        onValueChange = { update(index, card.copy(subtitle = it.ifBlank { null })) },
                        label = { Text("Subtitle") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    TextButton(onClick = { cards = cards.toMutableList().apply { removeAt(index) } }) {
                        Text("Remove card")
                    }
                    HorizontalDivider()
                }
            }
            item {
                TextButton(onClick = { cards = cards + MarkdownCard("", null, null) }) {
                    Text("Add card")
                }
            }
        }
    }
}

private data class TableCell(val row: Int, val column: Int)

@Composable
private fun LiveTable(
    table: MarkdownTable,
    sourcePath: String,
    notePaths: WorkspacePath.Catalog,
    roster: HouseholdRoster?,
    onOpenNote: (String) -> Unit,
    onOpenTag: (String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    onReplace: ((String) -> Unit)?,
    onFocusChange: (Boolean) -> Unit,
    focusDirection: Int?,
    onFocusConsumed: () -> Unit,
    onMoveOutside: ((Int) -> Boolean)?,
) {
    var activeCell by remember { mutableStateOf<TableCell?>(null) }
    val latestFocusChanged by rememberUpdatedState(onFocusChange)
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(activeCell) { latestFocusChanged(activeCell != null) }
    LaunchedEffect(focusDirection) {
        if (focusDirection != null && onReplace != null) {
            activeCell = if (focusDirection > 0) TableCell(-1, 0) else TableCell(table.rowCount - 1, table.columnCount - 1)
            onFocusConsumed()
        }
    }

    fun moveCell(row: Int, column: Int, direction: Int): Boolean {
        if (row in -1 until table.rowCount && column in 0 until table.columnCount) {
            activeCell = TableCell(row, column)
            return true
        }
        if (onMoveOutside?.invoke(direction) != true) return false
        activeCell = null
        return true
    }
    DisposableEffect(Unit) { onDispose { if (activeCell != null) latestFocusChanged(false) } }

    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Surface(
            shape = RoundedCornerShape(10.dp),
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            color = MaterialTheme.colorScheme.surface,
            modifier = Modifier.fillMaxWidth().testTag("markdown-table"),
        ) {
            Column(Modifier.horizontalScroll(rememberScrollState())) {
                for (row in -1 until table.rowCount) {
                    Row(
                        modifier = if (row < 0) {
                            Modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh)
                        } else {
                            Modifier
                        },
                    ) {
                        repeat(table.columnCount) { column ->
                            val cell = TableCell(row, column)
                            val text = table.cell(row, column)
                            val style = MaterialTheme.typography.bodyMedium.copy(
                                fontWeight = if (row < 0) FontWeight.Bold else FontWeight.Normal,
                                textAlign = when (table.alignment(column)) {
                                    MarkdownTableAlignment.START -> TextAlign.Start
                                    MarkdownTableAlignment.CENTER -> TextAlign.Center
                                    MarkdownTableAlignment.END -> TextAlign.End
                                },
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Box(
                                modifier = Modifier.width(144.dp)
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            ) {
                                if (activeCell == cell && onReplace != null) {
                                    val focus = remember(cell) { FocusRequester() }
                                    var hasFocused by remember(cell) { mutableStateOf(false) }
                                    var draft by remember(cell) { mutableStateOf(text) }
                                    LaunchedEffect(cell) {
                                        focus.requestFocus()
                                        keyboard?.show()
                                    }
                                    BasicTextField(
                                        value = draft,
                                        onValueChange = {
                                            draft = it
                                            onReplace(table.replacingCell(row, column, it))
                                        },
                                        singleLine = true,
                                        textStyle = style,
                                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                                        modifier = Modifier.fillMaxWidth().focusRequester(focus)
                                            .onPreviewKeyEvent { event ->
                                                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                                                when (event.key) {
                                                    Key.Tab -> if (event.isShiftPressed) {
                                                        if (column > 0) moveCell(row, column - 1, -1)
                                                        else moveCell(row - 1, table.columnCount - 1, -1)
                                                    } else {
                                                        if (column < table.columnCount - 1) moveCell(row, column + 1, 1)
                                                        else moveCell(row + 1, 0, 1)
                                                    }
                                                    Key.DirectionUp -> !event.isShiftPressed && moveCell(row - 1, column, -1)
                                                    Key.DirectionDown, Key.Enter -> !event.isShiftPressed && moveCell(row + 1, column, 1)
                                                    else -> false
                                                }
                                            }
                                            .onFocusChanged {
                                                if (hasFocused && !it.isFocused && activeCell == cell) {
                                                    activeCell = null
                                                }
                                                hasFocused = it.isFocused
                                            }
                                            .testTag("table-cell-editor"),
                                    )
                                } else {
                                    val begin = { activeCell = cell }
                                    InlineMarkdownText(
                                        text = text.ifBlank { " " },
                                        style = style,
                                        sourcePath = sourcePath,
                                        notePaths = notePaths,
                                        roster = roster,
                                        onOpenNote = onOpenNote,
                                        onOpenTag = onOpenTag,
                                        onOpenExternalUrl = onOpenExternalUrl,
                                        modifier = Modifier.fillMaxWidth()
                                            .testTag("table-cell-$row-$column")
                                            .then(if (onReplace == null) Modifier else Modifier
                                                .editOnUnclaimedTap { begin() }
                                                .semantics { onClick(label = "Edit cell") { begin(); true } }),
                                    )
                                }
                            }
                        }
                    }
                    if (row < table.rowCount - 1) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
        val cell = activeCell
        if (cell != null && onReplace != null) {
            Row {
                TextButton(onClick = { onReplace(table.insertingRow(cell.row)) }) { Text("Add row") }
                TextButton(onClick = { onReplace(table.insertingColumn(cell.column)) }) { Text("Add column") }
            }
        }
    }
}

@Composable
private fun InlineMarkdownText(
    text: String,
    style: TextStyle,
    sourcePath: String,
    notePaths: WorkspacePath.Catalog,
    roster: HouseholdRoster?,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    collaborators: List<PresenceInput> = emptyList(),
    onEditAt: ((Int) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val primaryColor = MaterialTheme.colorScheme.primary
    val codeBg = MaterialTheme.colorScheme.surfaceContainerHigh
    val inline = remember(text, sourcePath, notePaths, roster, primaryColor, codeBg, onEditAt != null) {
        buildInlineMarkdownAnnotatedString(
            text = text,
            sourcePath = sourcePath,
            notePaths = notePaths,
            roster = roster,
            primaryColor = primaryColor,
            codeBg = codeBg,
            onOpenNote = onOpenNote,
            onOpenTag = onOpenTag,
            onOpenExternalUrl = onOpenExternalUrl,
            trackOffsets = onEditAt != null,
        )
    }
    var textLayout by remember { mutableStateOf<TextLayoutResult?>(null) }

    val latestEdit by rememberUpdatedState(onEditAt)
    val latestOffsets by rememberUpdatedState(inline.offsets)
    val hitArea = if (onEditAt == null) Modifier else Modifier.editOnUnclaimedTap { tap ->
        textLayout?.getOffsetForPosition(tap)?.let { offset ->
            latestOffsets?.getOrNull(offset)?.let { latestEdit?.invoke(it) }
        }
    }
    Text(
        text = inline.text,
        style = style,
        onTextLayout = { textLayout = it },
        modifier = modifier.then(hitArea).drawBehind {
            val layout = textLayout ?: return@drawBehind
            drawCollaboratorIndicators(
                layout = layout,
                textLength = inline.text.length,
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

private fun Modifier.editOnUnclaimedTap(onEdit: (Offset) -> Unit): Modifier = pointerInput(Unit) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = true)
        val up = waitForUpOrCancellation() ?: return@awaitEachGesture
        up.consume()
        onEdit(up.position)
    }
}

// --- GFM Block & Inline Parsing ---

private sealed interface GfmBlock {
    data class Heading(val level: Int, val text: String) : GfmBlock
    data class Paragraph(val text: String, val offset: Int, val crlf: Boolean) : GfmBlock
    data class Blockquote(val children: List<GfmBlock>) : GfmBlock
    data class CodeBlock(
        val language: String?,
        val code: String,
        val inline: InlineWorkspaceBlock? = null,
        val inlineRange: Utf16Range? = null,
    ) : GfmBlock
    data class Cards(
        val spec: MarkdownCards,
        val code: String,
        val range: Utf16Range,
        val fenceRange: Utf16Range,
    ) : GfmBlock
    data class LinkList(
        val rows: List<LinkedRow>,
        val range: Utf16Range,
        val newline: String,
    ) : GfmBlock
    data class ListItem(val marker: String, val indentLevel: Int, val text: String) : GfmBlock
    data class Table(val table: MarkdownTable, val range: Utf16Range) : GfmBlock
    data object HorizontalRule : GfmBlock
    data class InlineImage(val alt: String, val target: String) : GfmBlock
}

private const val PROSE_GAP_PREFIX = "widget-prose-gap-"

private fun paragraphBreakAfter(text: String, eol: String): String = when {
    text.isEmpty() || text.endsWith(eol + eol) -> ""
    text.endsWith(eol) -> eol
    else -> eol + eol
}

private sealed interface EditorWidget {
    data object Table : EditorWidget
    data object Links : EditorWidget
    data object Cards : EditorWidget
    data class InlineView(val block: InlineWorkspaceBlock) : EditorWidget
}

private data class EditorSegment(
    val segment: NoteSegment,
    val range: Utf16Range,
    val sourceIndex: Int,
    val widget: EditorWidget? = null,
) {
    val isEditableProse: Boolean get() = segment is ProseSegment && widget == null
}

private fun SegmentedDocument.editorSegments(activeId: String?, gaps: Boolean): List<EditorSegment> {
    val blocks = splitWidgetSegments(activeId)
    if (!gaps) return blocks
    return buildList {
        for (block in blocks) {
            if (!block.isEditableProse && lastOrNull()?.isEditableProse != true) {
                val start = block.range.start
                add(EditorSegment(ProseSegment("$PROSE_GAP_PREFIX$start", ""), Utf16Range.ofLength(start, 0), block.sourceIndex))
            }
            add(block)
        }
    }
}

private fun SegmentedDocument.splitWidgetSegments(activeId: String?): List<EditorSegment> = buildList {
    segments.forEachIndexed { index, segment ->
        val range = segmentRanges[index]
        if (segment !is ProseSegment || segment.id == activeId) {
            add(EditorSegment(segment, range, index))
            return@forEachIndexed
        }
        val widgets = GfmReadParser.parse(segment.markdown).mapNotNull { block ->
            when (block) {
                is GfmBlock.Table -> block.range to EditorWidget.Table
                is GfmBlock.LinkList -> block.range to EditorWidget.Links
                is GfmBlock.Cards -> block.fenceRange to EditorWidget.Cards
                is GfmBlock.CodeBlock -> block.inline?.let { checkNotNull(block.inlineRange) to EditorWidget.InlineView(it) }
                else -> null
            }
        }
        if (widgets.isEmpty()) {
            add(EditorSegment(segment, range, index))
            return@forEachIndexed
        }
        fun addSlice(slice: Utf16Range, widget: EditorWidget? = null) {
            val markdown = slice.substring(segment.markdown)
            if (markdown.isBlank()) return
            val leadingBreaks = markdown.takeWhile { it == '\n' || it == '\r' }.length
            val trailingBreaks = markdown.takeLastWhile { it == '\n' || it == '\r' }.length
            val absolute = Utf16Range(range.start + slice.start + leadingBreaks, range.start + slice.endExclusive - trailingBreaks)
            val id = if (widget == null) "prose-${segment.id}-${slice.start}" else "widget-${absolute.start}"
            add(EditorSegment(ProseSegment(id, markdown.substring(leadingBreaks, markdown.length - trailingBreaks)), absolute, index, widget))
        }
        var cursor = 0
        for ((widgetRange, widget) in widgets) {
            addSlice(Utf16Range(cursor, widgetRange.start))
            addSlice(widgetRange, widget)
            cursor = widgetRange.endExclusive
        }
        addSlice(Utf16Range(cursor, segment.markdown.length))
    }
}

private object GfmReadParser {
    private val HEADING_REGEX = Regex("""^[ \t]{0,3}(#{1,6})[ \t]+(.*)$""")
    private val HR_REGEX = Regex("""^[ \t]{0,3}(?:[-*_][ \t]*){3,}$""")
    private val UNORDERED_LIST_REGEX = Regex("""^([ \t]*)([-+*])[ \t]+(.*)$""")
    private val ORDERED_LIST_REGEX = Regex("""^([ \t]*)(\d+)[.)][ \t]+(.*)$""")
    private val IMAGE_LINE_REGEX = Regex("""^!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)$""")

    fun parse(markdown: String): List<GfmBlock> {
        if (markdown.isBlank()) return emptyList()
        val rawLines = markdown.split('\n')
        val lines = rawLines.map { it.removeSuffix("\r") }
        var offset = 0
        val offsets = IntArray(rawLines.size) { index ->
            val start = offset
            offset += rawLines[index].length + 1
            start
        }
        val out = mutableListOf<GfmBlock>()
        val paragraphBuf = mutableListOf<String>()
        var firstParagraphLine = 0

        fun flushParagraph() {
            if (paragraphBuf.isEmpty()) return
            val joined = paragraphBuf.joinToString("\n")
            val trimmed = joined.trim()
            if (trimmed.isNotEmpty()) {
                val leading = joined.indexOf(trimmed)
                val crlf = rawLines[firstParagraphLine].endsWith("\r")
                out.add(GfmBlock.Paragraph(trimmed, offsets[firstParagraphLine] + leading, crlf))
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

            val fence = MarkdownFence.read(markdown, offsets[i])
            if (fence != null) {
                flushParagraph()
                while (i < lines.size && offsets[i] < fence.lineRange.endExclusive) i++
                val rawCode = fence.body.substring(markdown)
                val lang = fence.language
                val cards = if (lang.equals("cards", ignoreCase = true) && fence.isClosed) MarkdownCards.parse(rawCode) else null
                if (cards != null) {
                    out.add(GfmBlock.Cards(cards, rawCode, fence.body, fence.range))
                } else {
                    val inline = if (fence.isClosed) InlineWorkspaceBlock.parse(lang, rawCode) else null
                    out.add(GfmBlock.CodeBlock(lang, rawCode.replace("\r\n", "\n"), inline, fence.range.takeIf { inline != null }))
                }
                continue
            }

            if (i + 1 < lines.size && MarkdownTable.startsAt(line, lines[i + 1])) {
                flushParagraph()
                val tableStart = i
                i += 2
                while (i < lines.size && lines[i].isNotBlank() && '|' in lines[i]) i++
                val range = Utf16Range(offsets[tableStart], offsets[i - 1] + lines[i - 1].length)
                MarkdownTable.parse(range.substring(markdown))?.let { out.add(GfmBlock.Table(it, range)) }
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

            val rows = if (i == 0 || !isTopLevelBullet(lines[i - 1])) {
                linkedGroup(lines, i)
            } else {
                emptyList()
            }
            if (rows.isNotEmpty()) {
                flushParagraph()
                val start = i
                i += rows.size
                val range = Utf16Range(offsets[start], offsets[i - 1] + lines[i - 1].length)
                val newline = if ("\r\n" in markdown) "\r\n" else "\n"
                out.add(GfmBlock.LinkList(rows, range, newline))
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

            if (paragraphBuf.isEmpty()) firstParagraphLine = i
            paragraphBuf.add(line)
            i++
        }

        flushParagraph()
        return out
    }

    private fun isTopLevelBullet(line: String): Boolean =
        UNORDERED_LIST_REGEX.matchEntire(line)?.groupValues?.get(1) == ""

    private fun linkedGroup(lines: List<String>, start: Int): List<LinkedRow> {
        val rows = mutableListOf<LinkedRow>()
        var index = start
        while (index < lines.size) {
            val line = lines[index]
            val match = UNORDERED_LIST_REGEX.matchEntire(line) ?: break
            if (match.groupValues[1].isNotEmpty()) return emptyList()
            val link = MarkdownBlocks.parseItemLink(match.groupValues[3])
            if (link.target == null) return emptyList()
            rows.add(LinkedRow(line, link))
            index++
        }
        return rows
    }

    private fun countIndentColumns(prefix: String): Int {
        var cols = 0
        for (ch in prefix) {
            cols += if (ch == '\t') 2 else 1
        }
        return cols
    }


}

private val INLINE_MARKDOWN_TOKEN_REGEX = Regex(
    """(`[^`\r\n]+`|\*\*\*[^*\r\n]+\*\*\*|\*\*[^*\r\n]+\*\*|__[^_\r\n]+__|\*[^*\r\n]+\*|_[^_\r\n]+_|~~[^~\r\n]+~~|\[\[[^\]\r\n]+\]\]|\[[^\]\r\n]+\]\([^)\r\n]+\)|\[[^\]\r\n]+\.md\]|https?://\S+)"""
)

private data class InlinePresentation(val text: AnnotatedString, val offsets: IntArray?)

private fun buildInlineMarkdownAnnotatedString(
    text: String,
    sourcePath: String,
    notePaths: WorkspacePath.Catalog,
    roster: HouseholdRoster?,
    primaryColor: Color,
    codeBg: Color,
    onOpenNote: (path: String) -> Unit,
    onOpenTag: (tag: String) -> Unit,
    onOpenExternalUrl: (String) -> Unit,
    trackOffsets: Boolean,
): InlinePresentation {
    val sourceOffsets = if (trackOffsets) mutableListOf<Int>() else null
    val nonHashtagRanges = mutableListOf<Utf16Range>()
    val builder = AnnotatedString.Builder()
    var cursor = 0

    for (match in INLINE_MARKDOWN_TOKEN_REGEX.findAll(text)) {
        val mStart = match.range.first
        val mEnd = match.range.last + 1
        if (mStart < cursor) continue
        if (mStart > cursor) {
            builder.append(text.substring(cursor, mStart))
            sourceOffsets?.addAll(cursor until mStart)
        }

        val token = match.value
        fun appendToken(visible: String) {
            builder.append(visible)
            val found = token.indexOf(visible).coerceAtLeast(0)
            for (index in visible.indices) {
                sourceOffsets?.add((mStart + found + index).coerceAtMost(mEnd - 1))
            }
        }
        when {
            token.startsWith("`") && token.endsWith("`") && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val s = builder.length
                appendToken(inner)
                val e = builder.length
                val color = MarkdownCardColor.parse(inner, allowNamed = false)
                    ?.asColor()?.compositeOver(codeBg)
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
                appendToken(inner)
                builder.addStyle(
                    SpanStyle(fontWeight = FontWeight.Bold, fontStyle = FontStyle.Italic),
                    start = s,
                    end = builder.length,
                )
            }
            (token.startsWith("**") && token.endsWith("**") || token.startsWith("__") && token.endsWith("__")) && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val s = builder.length
                appendToken(inner)
                builder.addStyle(SpanStyle(fontWeight = FontWeight.Bold), start = s, end = builder.length)
            }
            (token.startsWith("*") && token.endsWith("*") || token.startsWith("_") && token.endsWith("_")) && token.length >= 2 -> {
                val inner = token.substring(1, token.length - 1)
                val s = builder.length
                appendToken(inner)
                builder.addStyle(SpanStyle(fontStyle = FontStyle.Italic), start = s, end = builder.length)
            }
            token.startsWith("~~") && token.endsWith("~~") && token.length >= 4 -> {
                val inner = token.substring(2, token.length - 2)
                val s = builder.length
                appendToken(inner)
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
                val resolved = notePaths.linkedNote(rawTarget, sourcePath)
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
                    appendToken(label)
                    builder.pop()
                } else {
                    appendToken(label)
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
                    appendToken(displayMention)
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
                    appendToken(rawLabel)
                    builder.pop()
                } else {
                    val resolved = notePaths.linkedNote(target, sourcePath)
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
                        appendToken(rawLabel)
                        builder.pop()
                    } else {
                        appendToken(rawLabel)
                    }
                }
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            token.startsWith("[") && token.endsWith("]") && token.lowercase(Locale.ROOT).endsWith(".md]") -> {
                val rawTarget = token.substring(1, token.length - 1).trim()
                val label = WorkspacePath.displayName(rawTarget)
                val resolved = notePaths.linkedNote(rawTarget, sourcePath)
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
                    appendToken(label)
                    builder.pop()
                } else {
                    appendToken(label)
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
                appendToken(token)
                builder.pop()
                nonHashtagRanges.add(Utf16Range(s, builder.length))
            }
            else -> appendToken(token)
        }

        cursor = mEnd
    }

    if (cursor < text.length) {
        builder.append(text.substring(cursor))
        sourceOffsets?.addAll(cursor until text.length)
    }
    sourceOffsets?.add(text.length)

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

    return InlinePresentation(builder.toAnnotatedString(), sourceOffsets?.toIntArray())
}
