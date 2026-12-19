package io.f7z.spiti.ui.editor

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.FormatIndentDecrease
import androidx.compose.material.icons.automirrored.filled.FormatIndentIncrease
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AlternateEmail
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.AutocompleteTrigger
import io.f7z.spiti.domain.markdown.ChecklistItem
import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.LeadNoteEdit
import io.f7z.spiti.domain.markdown.MarkdownBlock
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import io.f7z.spiti.domain.views.checklistPreview
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlinx.coroutines.launch

/**
 * Lazy child sub-note descriptor for an unlinked checklist item.
 * No file is written until the user types beyond `# Title` or attaches metadata.
 */
data class PendingSubNote(
    val parentPath: String,
    val block: MarkdownBlock,
) {
    val title: String
        get() = block.displayText.trim()

    val initialBody: String
        get() = "# $title\n"
}

data class PromotedSubNoteResult(
    val parentPath: String,
    val parentMarkdown: String,
    val expectedParentMarkdown: String,
    val childPath: String,
    val childMarkdown: String,
)

object ChecklistSubNotePromoter {
    fun proposedChildPath(
        pending: PendingSubNote,
        existingPaths: Set<String>,
    ): String = WorkspacePath.proposeChildPath(
        label = pending.title.ifEmpty { "To-do" },
        fromParentPath = pending.parentPath,
        existingPaths = existingPaths,
    )

    fun promote(
        parentSource: String,
        pending: PendingSubNote,
        childPath: String,
        initialBody: String,
        roster: HouseholdRoster?,
        dueIsoDate: String? = null,
        assignedReference: String? = null,
    ): PromotedSubNoteResult? {
        val parentDoc = NoteDocument(parentSource)

        val blocks = MarkdownBlocks.parse(parentDoc.body)
        val candidates = blocks.filter {
            it.isListItem && it.linkTarget == null && it.rawText == pending.block.rawText
        }
        val matchedBlock = candidates.firstOrNull { it.rawRange == pending.block.rawRange }
            ?: candidates.singleOrNull()
            ?: return null

        var childContent = initialBody
        if (dueIsoDate != null) {
            runCatching {
                childContent = NoteDocument(childContent).settingDueDate(dueIsoDate)
            }
        }
        if (assignedReference != null) {
            runCatching {
                childContent = NoteDocument(childContent).settingPerson(
                    NoteDocument.PersonField.ASSIGNED_TO,
                    assignedReference,
                )
            }
        }

        val relativeLink = WorkspacePath.relativeLink(from = pending.parentPath, to = childPath)
        val updatedParentBody = MarkdownBlocks.promoteItemToLink(
            inBody = parentDoc.body,
            block = matchedBlock,
            relativeLink = relativeLink,
        )
        val updatedParentSource = parentDoc.replacingBody(updatedParentBody)
        return PromotedSubNoteResult(
            parentPath = pending.parentPath,
            parentMarkdown = updatedParentSource,
            expectedParentMarkdown = parentSource,
            childPath = childPath,
            childMarkdown = childContent,
        )
    }
}

@Composable
fun ChecklistSection(
    segment: ChecklistSegment,
    segmentIndex: Int,
    parentPath: String,
    parentDocument: NoteDocument,
    persistedDocument: SegmentedDocument,
    isReadOnly: Boolean,
    notesMap: Map<String, String>,
    workspaceIndex: WorkspaceIndex,
    roster: HouseholdRoster?,
    focusedItemId: String?,
    onFocusItem: (String?) -> Unit,
    onMoveOutsideSegment: (direction: Int) -> Boolean,
    onBodyChanged: (String) -> Unit,
    onToggleChecklist: (suspend (source: String, line: Int) -> Int?)? = null,
    onSaveNote: (path: String, markdown: String) -> Unit,
    onSaveLinkedNote: (PromotedSubNoteResult) -> Unit,
    onOpenNote: (path: String) -> Unit,
    onOpenPendingSubNote: (PendingSubNote) -> Unit,
    modifier: Modifier = Modifier,
) {
    val persistedBody = parentDocument.body
    val scope = rememberCoroutineScope()
    var toggleError by remember(parentPath) { mutableStateOf(false) }
    var toggling by remember(parentPath) { mutableStateOf(false) }
    var dueDateTargetItem by remember(parentPath) { mutableStateOf<ChecklistItem?>(null) }
    var dueDateTargetTitle by remember(parentPath) { mutableStateOf<String?>(null) }
    var pendingFocusIndex by remember(parentPath) { mutableStateOf<Int?>(null) }

    fun effectiveBodyWithTitle(item: ChecklistItem, titleOverride: String?): String {
        val sanitized = titleOverride?.replace("\r\n", " ")?.replace('\n', ' ')
        if (sanitized == null || sanitized == item.title) return persistedBody
        return SegmentedDocumentCodec.updateChecklistItemTitle(
            inBody = persistedBody,
            persistedDocument = persistedDocument,
            itemId = item.id,
            newTitle = sanitized,
        ) ?: persistedBody
    }

    fun ensureChildNote(
        item: ChecklistItem,
        titleOverride: String? = null,
        dueIsoDate: String? = null,
        assignedReference: String? = null,
        initialQuickNote: String? = null,
    ): String? {
        if (isReadOnly) return null
        val existingTarget = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
        if (existingTarget != null && existingTarget in notesMap) {
            return existingTarget
        }
        val effectiveBody = effectiveBodyWithTitle(item, titleOverride)
        val effectiveDoc = if (effectiveBody === persistedBody) {
            persistedDocument
        } else {
            SegmentedDocumentCodec.parse(effectiveBody, preservingIdsFrom = persistedDocument.segments)
        }
        val block = SegmentedDocumentCodec.sourceChecklistBlock(
            inBody = effectiveBody,
            persistedDocument = effectiveDoc,
            itemId = item.id,
        ) ?: return null
        if (block.linkTarget != null) return null

        val pending = PendingSubNote(parentPath = parentPath, block = block)
        if (pending.title.isEmpty()) return null
        val childPath = ChecklistSubNotePromoter.proposedChildPath(pending, notesMap.keys)
        val initialBody = buildString {
            append(pending.initialBody)
            val noteText = initialQuickNote?.trim().orEmpty()
            if (noteText.isNotEmpty()) {
                append('\n')
                append(noteText)
                append('\n')
            }
        }
        val currentParentText = parentDocument.replacingBody(effectiveBody)
        val promoted = ChecklistSubNotePromoter.promote(
            parentSource = currentParentText,
            pending = pending,
            childPath = childPath,
            initialBody = initialBody,
            roster = roster,
            dueIsoDate = dueIsoDate,
            assignedReference = assignedReference,
        ) ?: return null
        onSaveLinkedNote(promoted.copy(expectedParentMarkdown = parentDocument.source))
        return promoted.childPath
    }

    fun updateDueDate(item: ChecklistItem, date: LocalDate?, titleOverride: String? = null) {
        if (isReadOnly) return
        val iso = date?.let { NoteDocument.formatISODate(it) }
        val existingPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            ?.takeIf { it in notesMap }
        if (existingPath != null) {
            val childText = notesMap[existingPath].orEmpty()
            val childDoc = NoteDocument(childText)
            runCatching { childDoc.settingDueDate(iso) }.getOrNull()?.let { updated ->
                if (updated != childText) onSaveNote(existingPath, updated)
            }
        } else if (iso != null) {
            ensureChildNote(item = item, titleOverride = titleOverride, dueIsoDate = iso)
        }
    }

    fun updateAssignee(item: ChecklistItem, member: HouseholdMember?, titleOverride: String? = null) {
        if (isReadOnly) return
        val ref = if (member != null && roster != null) member.reference(roster) else null
        val existingPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            ?.takeIf { it in notesMap }
        if (existingPath != null) {
            val childText = notesMap[existingPath].orEmpty()
            val childDoc = NoteDocument(childText)
            runCatching {
                childDoc.settingPerson(NoteDocument.PersonField.ASSIGNED_TO, ref)
            }.getOrNull()?.let { updated ->
                if (updated != childText) onSaveNote(existingPath, updated)
            }
        } else if (ref != null) {
            ensureChildNote(item = item, titleOverride = titleOverride, assignedReference = ref)
        }
    }

    fun moveItem(itemId: String, delta: Int) {
        if (isReadOnly) return
        val block = SegmentedDocumentCodec.sourceChecklistBlock(
            inBody = persistedBody,
            persistedDocument = persistedDocument,
            itemId = itemId,
        ) ?: return
        val allBlocks = MarkdownBlocks.parse(persistedBody)
        val blockIdx = allBlocks.indexOfFirst { it.rawRange.start == block.rawRange.start && it.isChecklist }
        if (blockIdx < 0) return
        val moved = MarkdownBlocks.moveSubtreeByStep(
            atSourceIndex = blockIdx,
            delta = delta,
            inBody = persistedBody,
        ) ?: return
        onBodyChanged(moved.first)
    }

    fun commitTitle(item: ChecklistItem, newTitle: String) {
        if (isReadOnly) return
        val sanitized = newTitle.replace("\r\n", " ").replace('\n', ' ')
        val childPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            ?.takeIf { it in notesMap }
        if (childPath != null) {
            val childText = notesMap[childPath].orEmpty()
            val updatedChild = SegmentedDocumentCodec.updatingLeadingTitle(childText, sanitized)
            if (updatedChild != childText) {
                onSaveNote(childPath, updatedChild)
            }
        }
        val updatedBody = SegmentedDocumentCodec.updateChecklistItemTitle(
            inBody = persistedBody,
            persistedDocument = persistedDocument,
            itemId = item.id,
            newTitle = sanitized,
        )
        if (updatedBody != null && updatedBody != persistedBody) {
            onBodyChanged(updatedBody)
        }
    }

    fun applyMention(item: ChecklistItem, member: HouseholdMember, strippedTitle: String) {
        if (isReadOnly) return
        val sanitized = strippedTitle.replace("\r\n", " ").replace('\n', ' ')
        val ref = roster?.let { member.reference(it) }
        val existingPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            ?.takeIf { it in notesMap }
        if (existingPath != null) {
            val childText = notesMap[existingPath].orEmpty()
            var updatedChild = SegmentedDocumentCodec.updatingLeadingTitle(childText, sanitized)
            if (sanitized.isNotBlank() && ref != null) {
                updatedChild = runCatching {
                    NoteDocument(updatedChild).settingPerson(NoteDocument.PersonField.ASSIGNED_TO, ref)
                }.getOrDefault(updatedChild)
            }
            val updatedParentBody = SegmentedDocumentCodec.updateChecklistItemTitle(
                inBody = persistedBody,
                persistedDocument = persistedDocument,
                itemId = item.id,
                newTitle = sanitized,
            )
            if (updatedChild != childText) {
                onSaveNote(existingPath, updatedChild)
            }
            if (updatedParentBody != null && updatedParentBody != persistedBody) {
                onBodyChanged(updatedParentBody)
            }
        } else if (sanitized.isNotBlank() && ref != null) {
            val promotedPath = ensureChildNote(
                item = item,
                titleOverride = sanitized,
                assignedReference = ref,
            )
            if (promotedPath == null) {
                commitTitle(item, sanitized)
            }
        } else {
            commitTitle(item, sanitized)
        }
    }

    fun commitQuickNote(item: ChecklistItem, baseline: String, draft: String) {
        if (isReadOnly) return
        val trimmed = draft.trim()
        if (trimmed == baseline) return
        val existingPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            ?.takeIf { it in notesMap }
        if (existingPath != null) {
            val childText = notesMap[existingPath].orEmpty()
            val edit = SegmentedDocumentCodec.leadNoteEdit(
                inSource = childText,
                baseline = baseline,
                draft = trimmed,
                titleFallback = item.title,
            )
            if (edit is LeadNoteEdit.Replace) {
                onSaveNote(existingPath, edit.source)
            }
        } else if (trimmed.isNotEmpty()) {
            ensureChildNote(item = item, initialQuickNote = trimmed)
        }
    }

    fun openSubNote(item: ChecklistItem, titleOverride: String? = null) {
        val targetPath = item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
        if (targetPath != null && targetPath in notesMap) {
            onOpenNote(targetPath)
            return
        }
        if (isReadOnly) return
        val effectiveBody = effectiveBodyWithTitle(item, titleOverride)
        val effectiveDoc = if (effectiveBody === persistedBody) {
            persistedDocument
        } else {
            onBodyChanged(effectiveBody)
            SegmentedDocumentCodec.parse(effectiveBody, preservingIdsFrom = persistedDocument.segments)
        }
        val block = SegmentedDocumentCodec.sourceChecklistBlock(
            inBody = effectiveBody,
            persistedDocument = effectiveDoc,
            itemId = item.id,
        ) ?: return
        val pending = PendingSubNote(parentPath = parentPath, block = block)
        if (pending.title.isNotEmpty()) {
            onOpenPendingSubNote(pending)
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("checklist-section-$segmentIndex"),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (toggleError) {
            Text("The todo changed. Review the note and try again.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        segment.items.forEachIndexed { itemIdx, item ->
            val resolvedChildPath = remember(item.linkTarget, parentPath) {
                item.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
            }
            val linkedEntry: WorkspaceEntrySummary? = remember(resolvedChildPath, workspaceIndex) {
                resolvedChildPath?.let { workspaceIndex.entry(it) }
            }
            val childSource = resolvedChildPath?.let { notesMap[it] }
            val childDoc = remember(childSource) { childSource?.let { NoteDocument(it) } }
            val displayTitle = linkedEntry?.title ?: item.wikilinkAlias?.takeIf { it.isNotBlank() } ?: item.title
            val preview = remember(linkedEntry, displayTitle) {
                checklistPreview(linkedEntry, displayTitle)
            }
            val isFocused = !isReadOnly && focusedItemId == item.id

            ChecklistItemRow(
                item = item,
                displayTitle = displayTitle,
                dueDate = childDoc?.dueDate,
                assignedReference = childDoc?.assignedTo,
                preview = preview,
                childLeadNote = remember(childSource) {
                    childSource?.let { SegmentedDocumentCodec.extractLeadNoteText(it) } ?: ""
                },
                roster = roster,
                isReadOnly = isReadOnly,
                isFocused = isFocused,
                canMoveUp = itemIdx > 0,
                canMoveDown = itemIdx < segment.items.lastIndex,
                hasLinkedTarget = resolvedChildPath != null && resolvedChildPath in notesMap,
                onToggle = {
                    if (!isReadOnly && !toggling) {
                        val source = SegmentedDocumentCodec.sourceChecklistBlock(persistedBody, persistedDocument, item.id)
                        if (source != null && onToggleChecklist != null) {
                            toggling = true
                            scope.launch {
                                try {
                                    toggleError = onToggleChecklist(parentDocument.source, source.rawRange.start) == null
                                } finally {
                                    toggling = false
                                }
                            }
                        } else if (source != null) {
                            MarkdownBlocks.checkedChecklistToggle(persistedBody, persistedBody, source.rawRange.start)
                                ?.body?.let(onBodyChanged)
                        }
                    }
                },
                onFocus = {
                    if (!isReadOnly) {
                        onFocusItem(item.id)
                    }
                },
                onCommitTitle = { updatedTitle ->
                    commitTitle(item, updatedTitle)
                },
                onMoveFocus = { direction ->
                    val sibling = segment.items.getOrNull(itemIdx + direction)
                    if (sibling != null) {
                        onFocusItem(sibling.id)
                        true
                    } else {
                        onMoveOutsideSegment(direction)
                    }
                },
                onEnterPressed = { currentTitle ->
                    if (!isReadOnly) {
                        val effectiveBody = effectiveBodyWithTitle(item, currentTitle)
                        val effectiveDoc = if (effectiveBody === persistedBody) {
                            persistedDocument
                        } else {
                            SegmentedDocumentCodec.parse(effectiveBody, preservingIdsFrom = persistedDocument.segments)
                        }
                        val updated = SegmentedDocumentCodec.insertChecklistItemAfter(
                            inBody = effectiveBody,
                            persistedDocument = effectiveDoc,
                            afterItemId = item.id,
                            title = "",
                            allowBreakoutToProse = false,
                        )
                        if (updated != null) {
                            pendingFocusIndex = itemIdx + 1
                            onBodyChanged(updated)
                        }
                    }
                },
                onSelectMention = { member, strippedTitle ->
                    applyMention(item, member, strippedTitle)
                },
                onSetAssignee = { member, currentTitle -> updateAssignee(item, member, titleOverride = currentTitle) },
                onPickDueDate = { currentTitle ->
                    dueDateTargetTitle = currentTitle
                    dueDateTargetItem = item
                },
                onSetQuickDue = { quickDate, currentTitle -> updateDueDate(item, quickDate, titleOverride = currentTitle) },
                onCommitQuickNote = { baseline, draft -> commitQuickNote(item, baseline, draft) },
                onIndent = { delta ->
                    if (!isReadOnly) {
                        SegmentedDocumentCodec.indentChecklistItem(
                            inBody = persistedBody,
                            persistedDocument = persistedDocument,
                            itemId = item.id,
                            delta = delta,
                        )?.let(onBodyChanged)
                    }
                },
                onMoveUp = { moveItem(item.id, -1) },
                onMoveDown = { moveItem(item.id, +1) },
                onDelete = {
                    if (!isReadOnly) {
                        SegmentedDocumentCodec.deleteChecklistItem(
                            inBody = persistedBody,
                            persistedDocument = persistedDocument,
                            itemId = item.id,
                        )?.let(onBodyChanged)
                        if (focusedItemId == item.id) onFocusItem(null)
                    }
                },
                onOpenSubNote = { currentTitle -> openSubNote(item, titleOverride = currentTitle) },
            )
        }

        if (!isReadOnly) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(
                    onClick = {
                        val nextIdx = segment.items.size
                        val updated = SegmentedDocumentCodec.appendChecklistItem(
                            inBody = persistedBody,
                            persistedDocument = persistedDocument,
                            segmentIndex = segmentIndex,
                            title = "",
                            indentLevel = 0,
                        )
                        if (updated != persistedBody) {
                            pendingFocusIndex = nextIdx
                            onBodyChanged(updated)
                        } else {
                            segment.items.lastOrNull()?.let { onFocusItem(it.id) }
                        }
                    },
                    modifier = Modifier
                        .size(36.dp)
                        .testTag("checklist-quick-add-$segmentIndex"),
                ) {
                    Icon(
                        imageVector = Icons.Default.Add,
                        contentDescription = "Add checklist item",
                        tint = MaterialTheme.colorScheme.primary,
                    )
                }
            }
        }
    }

    LaunchedEffect(pendingFocusIndex, segment.items) {
        val targetIdx = pendingFocusIndex ?: return@LaunchedEffect
        val targetItem = segment.items.getOrNull(targetIdx) ?: return@LaunchedEffect
        onFocusItem(targetItem.id)
        pendingFocusIndex = null
    }

    val dueItem = dueDateTargetItem
    if (dueItem != null) {
        val childPath = dueItem.linkTarget?.let { workspaceIndex.notePaths.existingLink(it, parentPath) }
        val existingDue = childPath?.let { notesMap[it] }?.let { NoteDocument(it).dueDate }
        IsoDatePickerDialog(
            initialDate = existingDue ?: LocalDate.now(),
            onConfirm = { picked ->
                val titleOverride = dueDateTargetTitle
                dueDateTargetItem = null
                dueDateTargetTitle = null
                updateDueDate(dueItem, picked, titleOverride = titleOverride)
            },
            onDismiss = {
                dueDateTargetItem = null
                dueDateTargetTitle = null
            },
        )
    }
}

@Composable
private fun ChecklistItemRow(
    item: ChecklistItem,
    displayTitle: String,
    dueDate: LocalDate?,
    assignedReference: String?,
    preview: String?,
    childLeadNote: String,
    roster: HouseholdRoster?,
    isReadOnly: Boolean,
    isFocused: Boolean,
    canMoveUp: Boolean,
    canMoveDown: Boolean,
    hasLinkedTarget: Boolean,
    onToggle: () -> Unit,
    onFocus: () -> Unit,
    onCommitTitle: (String) -> Unit,
    onMoveFocus: (direction: Int) -> Boolean,
    onEnterPressed: (String) -> Unit,
    onSelectMention: (HouseholdMember, String) -> Unit,
    onSetAssignee: (HouseholdMember?, String) -> Unit,
    onPickDueDate: (String) -> Unit,
    onSetQuickDue: (LocalDate?, String) -> Unit,
    onCommitQuickNote: (baseline: String, draft: String) -> Unit,
    onIndent: (Int) -> Unit,
    onMoveUp: () -> Unit,
    onMoveDown: () -> Unit,
    onDelete: () -> Unit,
    onOpenSubNote: (String) -> Unit,
) {
    var titleValue by remember(item.id) { mutableStateOf(TextFieldValue(displayTitle, TextRange(displayTitle.length))) }
    val draftTitle = titleValue.text
    var titleLayout by remember(item.id) { mutableStateOf<TextLayoutResult?>(null) }
    LaunchedEffect(displayTitle) {
        if (!isFocused && draftTitle != displayTitle) {
            titleValue = TextFieldValue(displayTitle, TextRange(displayTitle.length))
        }
    }
    var draftQuickNote by remember(item.id, childLeadNote) { mutableStateOf(childLeadNote) }
    var isDeleted by remember(item.id) { mutableStateOf(false) }
    var menuExpanded by remember { mutableStateOf(false) }
    var assigneeMenuExpanded by remember { mutableStateOf(false) }
    var dueMenuExpanded by remember { mutableStateOf(false) }
    val focusRequester = remember { FocusRequester() }

    val latestIsReadOnly by rememberUpdatedState(isReadOnly)
    val latestDisplayTitle by rememberUpdatedState(displayTitle)
    val latestChildLeadNote by rememberUpdatedState(childLeadNote)
    val latestDraftTitle by rememberUpdatedState(draftTitle)
    val latestDraftQuickNote by rememberUpdatedState(draftQuickNote)
    val latestOnCommitTitle by rememberUpdatedState(onCommitTitle)
    val latestOnCommitQuickNote by rememberUpdatedState(onCommitQuickNote)

    DisposableEffect(item.id) {
        onDispose {
            if (!latestIsReadOnly && !isDeleted) {
                if (hasLinkedTarget && latestDraftTitle != latestDisplayTitle) {
                    latestOnCommitTitle(latestDraftTitle)
                }
                if (latestDraftQuickNote.trim() != latestChildLeadNote) {
                    latestOnCommitQuickNote(latestChildLeadNote, latestDraftQuickNote)
                }
            }
        }
    }

    LaunchedEffect(isFocused) {
        if (isFocused && !isReadOnly) {
            runCatching { focusRequester.requestFocus() }
        }
    }

    val assignedLabel = remember(assignedReference, roster) {
        assignedReference?.let { NotePropertiesHelper.personLabel(it, roster) }
    }
    val dueLabel = remember(dueDate) {
        dueDate?.let { date ->
            val today = LocalDate.now()
            when (date) {
                today -> "Today"
                today.plusDays(1) -> "Tomorrow"
                else -> date.format(DateTimeFormatter.ofPattern("MMM d", Locale.getDefault()))
            }
        }
    }
    val isOverdueOrToday = dueDate != null && !dueDate.isAfter(LocalDate.now())

    val mentionTrigger = remember(isFocused, draftTitle) {
        if (!isFocused) null else AutocompleteTrigger.detect(draftTitle, draftTitle.length) as? AutocompleteTrigger.Mention
    }
    val mentionCandidates = remember(mentionTrigger, roster) {
        if (mentionTrigger == null || roster == null) {
            emptyList()
        } else {
            val q = mentionTrigger.query.lowercase(Locale.ROOT)
            roster.choices.filter { q.isEmpty() || it.name.lowercase(Locale.ROOT).contains(q) }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = (item.indentLevel * 20).dp)
            .clip(RoundedCornerShape(10.dp))
            .testTag("checklist-row-${item.id}"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 2.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Checkbox(
                checked = item.isChecked,
                onCheckedChange = { if (!isReadOnly) onToggle() },
                enabled = !isReadOnly,
                modifier = Modifier.testTag("checklist-checkbox-${item.id}"),
            )

            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(top = 10.dp, bottom = 4.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (isReadOnly || (hasLinkedTarget && !isFocused)) {
                    Text(
                        text = displayTitle.ifBlank { "To-do" },
                        style = MaterialTheme.typography.bodyLarge.copy(
                            color = if (item.isChecked) {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            } else if (hasLinkedTarget) {
                                MaterialTheme.colorScheme.primary
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            },
                            textDecoration = if (item.isChecked) TextDecoration.LineThrough else TextDecoration.None,
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .then(
                                if (hasLinkedTarget) Modifier.clickable(onClick = { onOpenSubNote(displayTitle) }) else Modifier
                            ),
                    )
                } else {
                    BasicTextField(
                        value = titleValue,
                        onValueChange = { next ->
                            if (next.text.contains('\n')) {
                                val cleaned = next.text.replace('\n', ' ').trimEnd()
                                titleValue = TextFieldValue(cleaned, TextRange(cleaned.length))
                                onEnterPressed(cleaned)
                            } else {
                                val changed = next.text != titleValue.text
                                titleValue = next
                                if (changed && !hasLinkedTarget) onCommitTitle(next.text)
                            }
                        },
                        onTextLayout = { titleLayout = it },
                        textStyle = MaterialTheme.typography.bodyLarge.copy(
                            color = if (item.isChecked) {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            } else if (hasLinkedTarget && !isFocused) {
                                MaterialTheme.colorScheme.primary
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            },
                            textDecoration = if (item.isChecked) TextDecoration.LineThrough else TextDecoration.None,
                        ),
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
                        keyboardActions = KeyboardActions(
                            onNext = { onEnterPressed(draftTitle) },
                        ),
                        decorationBox = { inner ->
                            if (draftTitle.isEmpty()) {
                                Text(
                                    text = "To-do",
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            inner()
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .focusRequester(focusRequester)
                            .onPreviewKeyEvent { event ->
                                if (event.type != KeyEventType.KeyDown || event.isShiftPressed ||
                                    titleValue.selection.min != titleValue.selection.max
                                ) return@onPreviewKeyEvent false
                                val caret = titleValue.selection.min
                                val layout = titleLayout
                                val line = layout?.getLineForOffset(caret.coerceIn(0, layout.layoutInput.text.length))
                                when (event.key) {
                                    Key.DirectionUp -> line == 0 && onMoveFocus(-1)
                                    Key.DirectionDown -> line != null && line == (layout?.lineCount ?: 0) - 1 && onMoveFocus(1)
                                    Key.Backspace -> caret == 0 && onMoveFocus(-1)
                                    else -> false
                                }
                            }
                            .onFocusChanged { focusState ->
                                if (focusState.isFocused) {
                                    onFocus()
                                } else if (hasLinkedTarget && draftTitle != displayTitle) {
                                    onCommitTitle(draftTitle)
                                }
                            }
                            .testTag("checklist-title-input-${item.id}"),
                    )
                }

                if (!preview.isNullOrBlank() && !isFocused) {
                    Text(
                        text = preview,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                if (dueLabel != null || assignedLabel != null) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (dueLabel != null) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Default.CalendarMonth,
                                    contentDescription = null,
                                    tint = if (isOverdueOrToday) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(13.dp),
                                )
                                Text(
                                    text = dueLabel,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = if (isOverdueOrToday) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        if (assignedLabel != null) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Person,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(13.dp),
                                )
                                Text(
                                    text = assignedLabel,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }

                if (isFocused && !isReadOnly) {
                    if (mentionCandidates.isNotEmpty() && mentionTrigger != null) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            mentionCandidates.forEach { member ->
                                Surface(
                                    shape = RoundedCornerShape(999.dp),
                                    color = MaterialTheme.colorScheme.primaryContainer,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .clickable {
                                            val stripped = (
                                                draftTitle.substring(0, mentionTrigger.range.start) +
                                                    draftTitle.substring(mentionTrigger.range.endExclusive)
                                                ).trim()
                                            titleValue = TextFieldValue(stripped, TextRange(stripped.length))
                                            onSelectMention(member, stripped)
                                        }
                                        .testTag("checklist-mention-chip-${member.id}"),
                                ) {
                                    Text(
                                        text = "@${member.name}",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                                    )
                                }
                            }
                        }
                    }

                    BasicTextField(
                        value = draftQuickNote,
                        onValueChange = { draftQuickNote = it },
                        textStyle = MaterialTheme.typography.bodySmall.copy(
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        ),
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(
                            onDone = { onCommitQuickNote(childLeadNote, draftQuickNote) },
                        ),
                        decorationBox = { inner ->
                            if (draftQuickNote.isEmpty()) {
                                Text(
                                    text = "Add Note",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                                )
                            }
                            inner()
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 2.dp)
                            .onFocusChanged { f ->
                                if (!f.isFocused && draftQuickNote.trim() != childLeadNote) {
                                    onCommitQuickNote(childLeadNote, draftQuickNote)
                                }
                            }
                            .testTag("checklist-quick-note-${item.id}"),
                    )

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(top = 2.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box {
                            ActionPill(
                                icon = Icons.Default.CalendarMonth,
                                label = dueLabel ?: "Due",
                                active = dueDate != null,
                                onClick = { dueMenuExpanded = true },
                                testTag = "checklist-due-pill-${item.id}",
                            )
                            DropdownMenu(
                                expanded = dueMenuExpanded,
                                onDismissRequest = { dueMenuExpanded = false },
                            ) {
                                DropdownMenuItem(
                                    text = { Text("Today") },
                                    onClick = {
                                        dueMenuExpanded = false
                                        onSetQuickDue(LocalDate.now(), draftTitle)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Tomorrow") },
                                    onClick = {
                                        dueMenuExpanded = false
                                        onSetQuickDue(LocalDate.now().plusDays(1), draftTitle)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Next Week") },
                                    onClick = {
                                        dueMenuExpanded = false
                                        onSetQuickDue(LocalDate.now().plusDays(7), draftTitle)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text("Choose Date\u2026") },
                                    onClick = {
                                        dueMenuExpanded = false
                                        onPickDueDate(draftTitle)
                                    },
                                )
                                if (dueDate != null) {
                                    HorizontalDivider()
                                    DropdownMenuItem(
                                        text = { Text("Clear Date", color = MaterialTheme.colorScheme.error) },
                                        onClick = {
                                            dueMenuExpanded = false
                                            onSetQuickDue(null, draftTitle)
                                        },
                                    )
                                }
                            }
                        }

                        Box {
                            ActionPill(
                                icon = Icons.Default.AlternateEmail,
                                label = assignedLabel ?: "Assign",
                                active = assignedLabel != null,
                                onClick = { assigneeMenuExpanded = true },
                                testTag = "checklist-assign-pill-${item.id}",
                            )
                            DropdownMenu(
                                expanded = assigneeMenuExpanded,
                                onDismissRequest = { assigneeMenuExpanded = false },
                            ) {
                                val choices = roster?.choices.orEmpty()
                                if (choices.isEmpty()) {
                                    DropdownMenuItem(
                                        text = { Text("No household members") },
                                        enabled = false,
                                        onClick = {},
                                    )
                                } else {
                                    choices.forEach { member ->
                                        DropdownMenuItem(
                                            text = { Text(member.choiceLabel(roster!!)) },
                                            onClick = {
                                                assigneeMenuExpanded = false
                                                onSetAssignee(member, draftTitle)
                                            },
                                        )
                                    }
                                    if (assignedReference != null) {
                                        HorizontalDivider()
                                        DropdownMenuItem(
                                            text = { Text("Clear Assignee") },
                                            onClick = {
                                                assigneeMenuExpanded = false
                                                onSetAssignee(null, draftTitle)
                                            },
                                        )
                                    }
                                }
                            }
                        }

                        ActionPill(
                            icon = if (item.indentLevel > 0) {
                                Icons.AutoMirrored.Filled.FormatIndentDecrease
                            } else {
                                Icons.AutoMirrored.Filled.FormatIndentIncrease
                            },
                            label = if (item.indentLevel > 0) "Outdent" else "Indent",
                            active = item.indentLevel > 0,
                            onClick = { onIndent(if (item.indentLevel > 0) -1 else 1) },
                            testTag = "checklist-indent-pill-${item.id}",
                        )

                        if (canMoveUp) {
                            ActionPill(
                                icon = Icons.Default.ArrowUpward,
                                label = "Up",
                                active = false,
                                onClick = onMoveUp,
                                testTag = "checklist-move-up-${item.id}",
                            )
                        }
                        if (canMoveDown) {
                            ActionPill(
                                icon = Icons.Default.ArrowDownward,
                                label = "Down",
                                active = false,
                                onClick = onMoveDown,
                                testTag = "checklist-move-down-${item.id}",
                            )
                        }

                        ActionPill(
                            icon = Icons.Default.ChevronRight,
                            label = if (hasLinkedTarget) "Open Note" else "Create Note",
                            active = hasLinkedTarget,
                            onClick = { onOpenSubNote(draftTitle) },
                            testTag = "checklist-open-subnote-${item.id}",
                        )
                    }
                }
            }

            if (hasLinkedTarget && !isFocused) {
                IconButton(
                    onClick = { onOpenSubNote(displayTitle) },
                    modifier = Modifier
                        .size(36.dp)
                        .padding(top = 6.dp)
                        .testTag("checklist-open-chevron-${item.id}"),
                ) {
                    Icon(
                        imageVector = Icons.Default.ChevronRight,
                        contentDescription = "Open sub-note",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            if (!isReadOnly) {
                Box(modifier = Modifier.padding(top = 4.dp)) {
                    IconButton(
                        onClick = { menuExpanded = true },
                        modifier = Modifier
                            .size(34.dp)
                            .testTag("checklist-more-${item.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.MoreVert,
                            contentDescription = "Checklist item actions",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false },
                    ) {
                        DropdownMenuItem(
                            text = { Text(if (hasLinkedTarget) "Open Note" else "Create Sub-Note") },
                            leadingIcon = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onOpenSubNote(draftTitle)
                            },
                        )
                        if (hasLinkedTarget && !isFocused) {
                            DropdownMenuItem(
                                text = { Text("Edit title") },
                                onClick = {
                                    menuExpanded = false
                                    onFocus()
                                },
                            )
                        }
                        DropdownMenuItem(
                            text = { Text("Due Date\u2026") },
                            leadingIcon = { Icon(Icons.Default.CalendarMonth, contentDescription = null) },
                            onClick = {
                                menuExpanded = false
                                onPickDueDate(draftTitle)
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(if (item.indentLevel > 0) "Outdent" else "Indent") },
                            leadingIcon = {
                                Icon(
                                    if (item.indentLevel > 0) {
                                        Icons.AutoMirrored.Filled.FormatIndentDecrease
                                    } else {
                                        Icons.AutoMirrored.Filled.FormatIndentIncrease
                                    },
                                    contentDescription = null,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onIndent(if (item.indentLevel > 0) -1 else 1)
                            },
                        )
                        if (canMoveUp) {
                            DropdownMenuItem(
                                text = { Text("Move Up") },
                                leadingIcon = { Icon(Icons.Default.ArrowUpward, contentDescription = null) },
                                onClick = {
                                    menuExpanded = false
                                    onMoveUp()
                                },
                            )
                        }
                        if (canMoveDown) {
                            DropdownMenuItem(
                                text = { Text("Move Down") },
                                leadingIcon = { Icon(Icons.Default.ArrowDownward, contentDescription = null) },
                                onClick = {
                                    menuExpanded = false
                                    onMoveDown()
                                },
                            )
                        }
                        HorizontalDivider()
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
                                isDeleted = true
                                onDelete()
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ActionPill(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    active: Boolean,
    onClick: () -> Unit,
    testTag: String,
) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = if (active) {
            MaterialTheme.colorScheme.primaryContainer
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .clickable(onClick = onClick)
            .testTag(testTag),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (active) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(14.dp),
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                fontWeight = FontWeight.Medium,
                color = if (active) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
