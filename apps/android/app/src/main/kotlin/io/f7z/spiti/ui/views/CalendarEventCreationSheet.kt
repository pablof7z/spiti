package io.f7z.spiti.ui.views

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircleOutline
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.f7z.spiti.ui.theme.spitiPrimaryActionColors
import io.f7z.spiti.domain.views.CalendarDestinationOption
import io.f7z.spiti.domain.views.CalendarDestinationPickerModel
import io.f7z.spiti.domain.views.CalendarEventCreationKind
import io.f7z.spiti.domain.views.CalendarEventDraft
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.ui.theme.SpitiColors
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale

private enum class ActiveDateTimeModal {
    START_DATE,
    START_TIME,
    END_DATE,
    END_TIME,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CalendarEventCreationSheet(
    initialDraft: CalendarEventDraft,
    sidebarNodes: List<WorkspaceSidebarNode>,
    isExpandedLayout: Boolean = false,
    onDismiss: () -> Unit,
    onSave: suspend (CalendarEventDraft) -> String?,
) {
    val scope = rememberCoroutineScope()
    var saving by remember(initialDraft.id) { mutableStateOf(false) }
    var saveErrorMessage by remember(initialDraft.id) { mutableStateOf<String?>(null) }
    fun save(draft: CalendarEventDraft) {
        if (!draft.canSave || saving) return
        saving = true
        saveErrorMessage = null
        scope.launch {
            try {
                val error = onSave(draft)
                if (error == null) onDismiss() else saveErrorMessage = error
            } finally {
                saving = false
            }
        }
    }
    val dismissIfIdle = { if (!saving) onDismiss() }
    if (isExpandedLayout) {
        Dialog(
            onDismissRequest = dismissIfIdle,
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.surface,
                tonalElevation = 4.dp,
                modifier = Modifier
                    .widthIn(min = 340.dp, max = 460.dp)
                    .heightIn(max = 680.dp)
                    .padding(16.dp),
            ) {
                CalendarEventCreationBody(
                    initialDraft = initialDraft,
                    sidebarNodes = sidebarNodes,
                    onDismiss = dismissIfIdle,
                    onSave = ::save,
                    saving = saving,
                    saveErrorMessage = saveErrorMessage,
                    onEditTitle = { saveErrorMessage = null },
                )
            }
        }
    } else {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        ModalBottomSheet(
            onDismissRequest = dismissIfIdle,
            sheetState = sheetState,
        ) {
            CalendarEventCreationBody(
                initialDraft = initialDraft,
                sidebarNodes = sidebarNodes,
                onDismiss = dismissIfIdle,
                onSave = ::save,
                saving = saving,
                saveErrorMessage = saveErrorMessage,
                onEditTitle = { saveErrorMessage = null },
                modifier = Modifier.imePadding(),
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CalendarEventCreationBody(
    initialDraft: CalendarEventDraft,
    sidebarNodes: List<WorkspaceSidebarNode>,
    onDismiss: () -> Unit,
    onSave: (CalendarEventDraft) -> Unit,
    saving: Boolean,
    saveErrorMessage: String?,
    onEditTitle: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var draft by remember(initialDraft.id) { mutableStateOf(initialDraft) }
    var isEditingDates by remember(initialDraft.id) { mutableStateOf(true) }
    var isPickingDestination by remember(initialDraft.id) { mutableStateOf(false) }
    var destinationQuery by remember(initialDraft.id) { mutableStateOf("") }
    var activeModal by remember { mutableStateOf<ActiveDateTimeModal?>(null) }

    val treeOptions = remember(sidebarNodes) {
        CalendarDestinationPickerModel.buildTreeOptions(sidebarNodes)
    }
    val selectedDestination = remember(draft.destinationDirectory, treeOptions) {
        resolveDestinationOption(draft.destinationDirectory, treeOptions)
    }
    val filteredDestinations = remember(treeOptions, destinationQuery) {
        CalendarDestinationPickerModel.filterOptions(treeOptions, destinationQuery)
    }


    val dateFormatter = remember { DateTimeFormatter.ofPattern("EEE, MMM d, yyyy", Locale.getDefault()) }
    val timeFormatter = remember { DateTimeFormatter.ofPattern("h:mm a", Locale.getDefault()) }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 14.dp)
            .testTag("calendar-event-creation-sheet"),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = if (draft.kind == CalendarEventCreationKind.DUE) "New Due Item" else "New Event",
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold,
        )

        SingleChoiceSegmentedButtonRow(
            modifier = Modifier
                .fillMaxWidth()
                .testTag("calendar-event-kind-picker"),
        ) {
            CalendarEventCreationKind.entries.forEachIndexed { index, kind ->
                SegmentedButton(
                    selected = draft.kind == kind,
                    enabled = !saving,
                    onClick = { draft = draft.withKind(kind) },
                    shape = SegmentedButtonDefaults.itemShape(
                        index = index,
                        count = CalendarEventCreationKind.entries.size,
                    ),
                    modifier = Modifier.testTag("calendar-event-kind-${kind.rawValue}"),
                ) {
                    Text(kind.label)
                }
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.Top,
        ) {
            Box(
                modifier = Modifier
                    .padding(top = 6.dp)
                    .width(4.dp)
                    .height(48.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(
                        if (draft.kind == CalendarEventCreationKind.DUE) {
                            SpitiColors.WarningLight
                        } else {
                            MaterialTheme.colorScheme.primary
                        }
                    ),
            )
            OutlinedTextField(
                value = draft.title,
                enabled = !saving,
                onValueChange = {
                    draft = draft.copy(title = it)
                    onEditTitle()
                },
                placeholder = {
                    Text(if (draft.kind == CalendarEventCreationKind.DUE) "Title" else "New Event")
                },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(
                    onDone = {
                        if (draft.canSave && !isPickingDestination) {
                            onSave(draft)
                        }
                    },
                ),
                modifier = Modifier
                    .weight(1f)
                    .testTag("calendar-event-title-field"),
            )
        }

        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .clickable { isEditingDates = !isEditingDates }
                        .padding(vertical = 4.dp)
                        .testTag("calendar-event-date-summary"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = draft.summaryDateText(),
                        style = MaterialTheme.typography.titleSmall,
                        modifier = Modifier.weight(1f),
                    )
                    Icon(
                        imageVector = if (isEditingDates) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = if (isEditingDates) "Collapse dates" else "Expand dates",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                AnimatedVisibility(visible = isEditingDates) {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        if (draft.kind == CalendarEventCreationKind.DUE) {
                            DateTimePickerRow(
                                label = "Due Date",
                                dateText = draft.start.toLocalDate().format(dateFormatter),
                                timeText = null,
                                onPickDate = { activeModal = ActiveDateTimeModal.START_DATE },
                                onPickTime = null,
                                dateTestTag = "calendar-event-start-date-button",
                            )
                        } else {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text("All-day", style = MaterialTheme.typography.bodyMedium)
                                Switch(
                                    checked = draft.isAllDay,
                                    onCheckedChange = { draft = draft.withAllDay(it) },
                                    modifier = Modifier.testTag("calendar-event-all-day-toggle"),
                                )
                            }

                            DateTimePickerRow(
                                label = "Starts",
                                dateText = draft.start.toLocalDate().format(dateFormatter),
                                timeText = if (draft.isAllDay) null else draft.start.toLocalTime().format(timeFormatter),
                                onPickDate = { activeModal = ActiveDateTimeModal.START_DATE },
                                onPickTime = { activeModal = ActiveDateTimeModal.START_TIME },
                                dateTestTag = "calendar-event-start-date-button",
                                timeTestTag = "calendar-event-start-time-button",
                            )

                            DateTimePickerRow(
                                label = "Ends",
                                dateText = draft.end.toLocalDate().format(dateFormatter),
                                timeText = if (draft.isAllDay) null else draft.end.toLocalTime().format(timeFormatter),
                                onPickDate = { activeModal = ActiveDateTimeModal.END_DATE },
                                onPickTime = { activeModal = ActiveDateTimeModal.END_TIME },
                                dateTestTag = "calendar-event-end-date-button",
                                timeTestTag = "calendar-event-end-time-button",
                            )
                        }
                    }
                }
            }
        }

        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .clickable {
                            isPickingDestination = !isPickingDestination
                            if (!isPickingDestination) destinationQuery = ""
                        }
                        .padding(vertical = 4.dp)
                        .testTag("calendar-event-destination-button"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    DestinationOptionLeadingIcon(selectedDestination)
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = selectedDestination.displaySummary,
                            style = MaterialTheme.typography.titleSmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = draft.previewRelativePath(),
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Icon(
                        imageVector = if (isPickingDestination) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                        contentDescription = "Choose destination folder",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                AnimatedVisibility(visible = isPickingDestination) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        OutlinedTextField(
                            value = destinationQuery,
                            onValueChange = { destinationQuery = it },
                            placeholder = { Text("Search folders or type folder/sub...") },
                            leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                            trailingIcon = if (destinationQuery.isNotEmpty()) {
                                {
                                    IconButton(onClick = { destinationQuery = "" }) {
                                        Icon(Icons.Default.Close, contentDescription = "Clear")
                                    }
                                }
                            } else {
                                null
                            },
                            singleLine = true,
                            modifier = Modifier
                                .fillMaxWidth()
                                .testTag("calendar-event-destination-search"),
                        )

                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 200.dp)
                                .verticalScroll(rememberScrollState()),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            filteredDestinations.forEach { option ->
                                val isSelected = option.directory.equals(draft.destinationDirectory, ignoreCase = true)
                                val indent = if (destinationQuery.isEmpty() && !option.isNewPath) {
                                    (option.depth * 14).dp
                                } else {
                                    0.dp
                                }
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(
                                            if (isSelected) MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f)
                                            else MaterialTheme.colorScheme.surface
                                        )
                                        .clickable {
                                            draft = draft.copy(destinationDirectory = option.directory)
                                            isPickingDestination = false
                                            destinationQuery = ""
                                        }
                                        .padding(start = 8.dp + indent, end = 10.dp, top = 8.dp, bottom = 8.dp)
                                        .testTag("calendar-destination-option-${option.directory.ifEmpty { "home" }}"),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    DestinationOptionLeadingIcon(option)
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = if (option.isNewPath) "Create \"${option.directory}/\"" else option.title,
                                            style = MaterialTheme.typography.bodyMedium,
                                            fontWeight = if (isSelected || option.isNewPath) FontWeight.Medium else FontWeight.Normal,
                                            color = if (option.isNewPath) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        val sub = option.breadcrumb
                                        if (!sub.isNullOrEmpty()) {
                                            Text(
                                                text = sub,
                                                style = MaterialTheme.typography.labelSmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                    }
                                    if (isSelected) {
                                        Icon(
                                            imageVector = Icons.Default.Check,
                                            contentDescription = "Selected",
                                            tint = MaterialTheme.colorScheme.primary,
                                            modifier = Modifier.size(18.dp),
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        OutlinedTextField(
            value = draft.notes,
            onValueChange = { draft = draft.copy(notes = it) },
            placeholder = { Text("Add Notes") },
            minLines = 2,
            maxLines = 4,
            modifier = Modifier
                .fillMaxWidth()
                .testTag("calendar-event-notes-field"),
        )

        if (saveErrorMessage != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.testTag("calendar-event-save-error"),
            ) {
                Icon(
                    imageVector = Icons.Default.Warning,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.error,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = saveErrorMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 4.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(
                onClick = onDismiss,
                enabled = !saving,
                modifier = Modifier.testTag("calendar-event-cancel-button"),
            ) {
                Text("Cancel")
            }
            Button(
                colors = spitiPrimaryActionColors(),
                onClick = { onSave(draft) },
                enabled = draft.canSave && !saving,
                modifier = Modifier.testTag("calendar-event-save-button"),
            ) {
                Text("Save")
            }
        }
    }

    when (activeModal) {
        ActiveDateTimeModal.START_DATE -> {
            MaterialCalendarDateDialog(
                initialDate = draft.start.toLocalDate(),
                onDismiss = { activeModal = null },
                onConfirm = { picked ->
                    draft = draft.withStart(LocalDateTime.of(picked, draft.start.toLocalTime()))
                    activeModal = null
                },
            )
        }
        ActiveDateTimeModal.END_DATE -> {
            MaterialCalendarDateDialog(
                initialDate = draft.end.toLocalDate(),
                onDismiss = { activeModal = null },
                onConfirm = { picked ->
                    draft = draft.withEnd(LocalDateTime.of(picked, draft.end.toLocalTime()))
                    activeModal = null
                },
            )
        }
        ActiveDateTimeModal.START_TIME -> {
            MaterialCalendarTimeDialog(
                initialTime = draft.start.toLocalTime(),
                onDismiss = { activeModal = null },
                onConfirm = { picked ->
                    draft = draft.withStart(LocalDateTime.of(draft.start.toLocalDate(), picked))
                    activeModal = null
                },
            )
        }
        ActiveDateTimeModal.END_TIME -> {
            MaterialCalendarTimeDialog(
                initialTime = draft.end.toLocalTime(),
                onDismiss = { activeModal = null },
                onConfirm = { picked ->
                    draft = draft.withEnd(LocalDateTime.of(draft.end.toLocalDate(), picked))
                    activeModal = null
                },
            )
        }
        null -> {}
    }
}

@Composable
private fun DateTimePickerRow(
    label: String,
    dateText: String,
    timeText: String?,
    onPickDate: () -> Unit,
    onPickTime: (() -> Unit)?,
    dateTestTag: String,
    timeTestTag: String = "",
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.weight(1f),
        )
        OutlinedButton(
            onClick = onPickDate,
            modifier = Modifier.testTag(dateTestTag),
        ) {
            Text(dateText, maxLines = 1)
        }
        if (timeText != null && onPickTime != null) {
            OutlinedButton(
                onClick = onPickTime,
                modifier = Modifier.testTag(timeTestTag),
            ) {
                Text(timeText, maxLines = 1)
            }
        }
    }
}

@Composable
private fun DestinationOptionLeadingIcon(option: CalendarDestinationOption) {
    when {
        option.isNewPath -> Icon(
            imageVector = Icons.Default.AddCircleOutline,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(18.dp),
        )
        option.icon != null -> Text(
            text = option.icon!!,
            style = MaterialTheme.typography.bodyLarge,
        )
        option.directory.isEmpty() -> Icon(
            imageVector = Icons.Default.Home,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(18.dp),
        )
        option.isDirectory -> Icon(
            imageVector = Icons.Default.Folder,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp),
        )
        else -> Icon(
            imageVector = Icons.Default.Description,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp),
        )
    }
}

private fun resolveDestinationOption(
    directory: String,
    options: List<CalendarDestinationOption>,
): CalendarDestinationOption {
    val clean = directory.trim('/')
    options.firstOrNull { it.directory.equals(clean, ignoreCase = true) }?.let { return it }
    val parts = clean.split('/').filter { it.isNotEmpty() }
    val leaf = parts.lastOrNull() ?: "Home"
    val parent = parts.dropLast(1).joinToString("/")
    return CalendarDestinationOption(
        id = "custom:${clean.lowercase(Locale.ROOT)}",
        directory = clean,
        title = leaf,
        breadcrumb = parent.ifEmpty { null },
        depth = parts.size,
        icon = null,
        isDirectory = true,
        isNewPath = false,
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MaterialCalendarDateDialog(
    initialDate: LocalDate,
    onDismiss: () -> Unit,
    onConfirm: (LocalDate) -> Unit,
) {
    val initialUtcMs = remember(initialDate) {
        initialDate.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    }
    val pickerState = rememberDatePickerState(initialSelectedDateMillis = initialUtcMs)
    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(
                onClick = {
                    val ms = pickerState.selectedDateMillis ?: initialUtcMs
                    val picked = Instant.ofEpochMilli(ms).atZone(ZoneOffset.UTC).toLocalDate()
                    onConfirm(picked)
                },
            ) {
                Text("OK")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !saving) {
                Text("Cancel")
            }
        },
    ) {
        DatePicker(state = pickerState)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MaterialCalendarTimeDialog(
    initialTime: LocalTime,
    onDismiss: () -> Unit,
    onConfirm: (LocalTime) -> Unit,
) {
    val timeState = rememberTimePickerState(
        initialHour = initialTime.hour,
        initialMinute = initialTime.minute,
    )
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Select Time") },
        text = {
            TimePicker(state = timeState)
        },
        confirmButton = {
            TextButton(
                onClick = { onConfirm(LocalTime.of(timeState.hour, timeState.minute)) },
            ) {
                Text("OK")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !saving) {
                Text("Cancel")
            }
        },
    )
}
