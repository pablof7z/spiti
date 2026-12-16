package io.f7z.spiti.ui.editor

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Mood
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Phone
import androidx.compose.material.icons.filled.Sms
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.f7z.spiti.domain.markdown.FrontmatterProperty
import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.ui.commands.LocalQuickActionPropertyChoices
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceDateRange
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

sealed interface NotePropertyChange {
    data class Save(val key: String, val value: String, val renaming: String? = null) : NotePropertyChange
    data class Remove(val key: String) : NotePropertyChange
    data class SetPerson(val field: NoteDocument.PersonField, val reference: String?) : NotePropertyChange
    data class SetDueDate(val isoDate: String?) : NotePropertyChange
    data class SetCalendarDate(val isoDate: String?) : NotePropertyChange
    data class SetDateRange(val range: WorkspaceDateRange?) : NotePropertyChange
    data class SetIcon(val icon: String?) : NotePropertyChange

    fun applyTo(source: String): String {
        val document = NoteDocument(source)
        return when (this) {
            is Save -> document.settingProperty(key = key, value = value, renaming = renaming)
            is Remove -> document.removingProperty(key = key)
            is SetPerson -> document.settingPerson(field = field, reference = reference)
            is SetDueDate -> document.settingDueDate(isoDate)
            is SetCalendarDate -> document.settingCalendarDate(isoDate)
            is SetDateRange -> document.settingDateRange(range)
            is SetIcon -> document.settingIcon(icon)
        }
    }
}

object ContactMessagingUri {
    fun normalizedPhone(raw: String): String {
        val trimmed = raw.trim()
        val sb = StringBuilder()
        for (ch in trimmed) {
            if (ch.isDigit()) {
                sb.append(ch)
            } else if (ch == '+' && sb.isEmpty()) {
                sb.append(ch)
            }
        }
        return sb.toString()
    }

    fun call(phone: String): Uri? {
        val normalized = normalizedPhone(phone)
        if (normalized.none { it.isDigit() }) return null
        return Uri.parse("tel:$normalized")
    }

    fun sms(phone: String): Uri? {
        val normalized = normalizedPhone(phone)
        if (normalized.none { it.isDigit() }) return null
        return Uri.parse("sms:$normalized")
    }

    fun whatsApp(phone: String): Uri? {
        val digits = normalizedPhone(phone).filter { it.isDigit() }
        if (digits.isEmpty()) return null
        return Uri.parse("https://wa.me/$digits")
    }

    fun email(raw: String): Uri? {
        val trimmed = raw.trim()
        if (trimmed.count { it == '@' } != 1 || trimmed.startsWith('@') || trimmed.endsWith('@')) return null
        if (trimmed.any { it.isWhitespace() || it.isISOControl() || it in "?,;#&:/<>" }) return null
        return Uri.parse("mailto:${Uri.encode(trimmed, "@+")}")
    }

    fun web(raw: String): Uri? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() || it.isISOControl() || it == '\\' }) return null
        val parsed = Uri.parse(trimmed)
        val url = when (parsed.scheme?.lowercase(Locale.ROOT)) {
            "http", "https" -> parsed.normalizeScheme()
            null -> {
                if (trimmed.startsWith('/') || '.' !in trimmed.substringBefore('/')) return null
                Uri.parse("https://$trimmed")
            }
            else -> return null
        }
        return url.takeIf { it.isHierarchical && !it.host.isNullOrBlank() && it.userInfo == null }
    }

    fun launchDial(context: Context, phone: String): Boolean {
        val uri = call(phone) ?: return false
        return runCatching {
            context.startActivity(Intent(Intent.ACTION_DIAL, uri))
            true
        }.getOrDefault(false)
    }

    fun launchSms(context: Context, phone: String): Boolean {
        val uri = sms(phone) ?: return false
        return runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, uri))
            true
        }.getOrDefault(false)
    }

    fun launchEmail(context: Context, address: String): Boolean {
        val uri = email(address) ?: return false
        return runCatching {
            context.startActivity(Intent(Intent.ACTION_SENDTO, uri))
            true
        }.getOrDefault(false)
    }

    fun launchWeb(context: Context, rawUrl: String): Boolean {
        val uri = web(rawUrl) ?: return false
        return runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, uri))
            true
        }.getOrDefault(false)
    }
}

private enum class PropertyValueKind {
    DUE,
    DATE,
    DATE_RANGE,
    PERSON_CREATED_BY,
    PERSON_ASSIGNED_TO,
    PHONE,
    EMAIL,
    URL,
    TEXT;

    companion object {
        private val PHONE_KEYS = setOf("phone", "mobile", "tel", "telephone", "cell")
        private val EMAIL_KEYS = setOf("email", "mail")
        private val URL_KEYS = setOf("url", "website", "link")

        fun classify(key: String, value: String = ""): PropertyValueKind {
            val normalized = key.trim().lowercase(Locale.ROOT)
            val lowerValue = value.trim().lowercase(Locale.ROOT)
            return when {
                normalized == "due" -> DUE
                normalized == "date" -> DATE
                normalized == "date-range" -> DATE_RANGE
                normalized == "created by" -> PERSON_CREATED_BY
                normalized == "assigned to" -> PERSON_ASSIGNED_TO
                normalized in PHONE_KEYS -> PHONE
                normalized in EMAIL_KEYS -> EMAIL
                normalized in URL_KEYS ||
                    lowerValue.startsWith("http://") ||
                    lowerValue.startsWith("https://") -> URL
                else -> TEXT
            }
        }
    }
}

object NotePropertiesHelper {
    private val SHORT_DATE_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(Locale.getDefault())
    private val SHORT_TIME_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(Locale.getDefault())

    fun personLabel(reference: String, roster: HouseholdRoster?): String {
        if (roster != null) {
            val member = roster.memberForReference(reference)
            if (member != null) {
                val label = member.choiceLabel(roster)
                return if (member.active) label else "$label (former member)"
            }
        }
        return HouseholdMember.fallbackName(reference)
    }

    fun summaryItems(
        document: NoteDocument,
        roster: HouseholdRoster?,
        autoHideKeys: List<String>,
    ): List<String> {
        val hidden = autoHideKeys.map { it.trim().lowercase(Locale.ROOT) }.toSet()
        fun isHidden(key: String): Boolean = key.trim().lowercase(Locale.ROOT) in hidden

        val items = mutableListOf<String>()
        if (document.isLocked && document.lockedBy != null) {
            items.add("Locked by: ${personLabel(document.lockedBy!!, roster)}")
        }
        if (!isHidden("created by") && document.createdBy != null) {
            items.add("Created by: ${personLabel(document.createdBy!!, roster)}")
        }
        if (!isHidden("assigned to") && document.assignedTo != null) {
            items.add("Assigned to: ${personLabel(document.assignedTo!!, roster)}")
        }
        for (prop in document.customProperties) {
            if (isHidden(prop.key)) continue
            val trimmedVal = prop.value.trim()
            if (trimmedVal.isEmpty()) {
                items.add(prop.key)
            } else {
                items.add("${prop.key}: $trimmedVal")
            }
        }
        if (!isHidden("date") && document.calendarDate != null) {
            items.add("Date: ${document.calendarDate!!.format(SHORT_DATE_FORMATTER)}")
        }
        if (!isHidden("due") && document.dueDate != null) {
            items.add("Due: ${document.dueDate!!.format(SHORT_DATE_FORMATTER)}")
        }
        if (!isHidden("date-range") && document.dateRange != null) {
            items.add("Date range: ${formatDateRangeSummary(document.dateRange!!)}")
        }
        return items
    }

    fun formatDateRangeSummary(range: WorkspaceDateRange): String {
        val endDate = range.effectiveEndDate
        return if (range.hasTime) {
            val st = range.startTime ?: LocalTime.MIDNIGHT
            val et = range.endTime ?: LocalTime.of(23, 59)
            "${range.startDate.format(SHORT_DATE_FORMATTER)} ${st.format(SHORT_TIME_FORMATTER)} \u2013 " +
                "${endDate.format(SHORT_DATE_FORMATTER)} ${et.format(SHORT_TIME_FORMATTER)}"
        } else if (range.startDate == endDate) {
            range.startDate.format(SHORT_DATE_FORMATTER)
        } else {
            "${range.startDate.format(SHORT_DATE_FORMATTER)} \u2013 ${endDate.format(SHORT_DATE_FORMATTER)}"
        }
    }
}

@Composable
fun PageIconButton(
    icon: String?,
    allowsEditing: Boolean,
    showPlaceholderWhenUnset: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    if (icon == null && (!allowsEditing || !showPlaceholderWhenUnset)) return

    Surface(
        shape = RoundedCornerShape(10.dp),
        color = if (icon == null) MaterialTheme.colorScheme.surfaceContainerLow else MaterialTheme.colorScheme.surfaceContainer,
        border = if (icon == null) BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant) else null,
        modifier = modifier
            .size(40.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(enabled = allowsEditing, onClick = onClick)
            .testTag("page-icon-button"),
    ) {
        Box(contentAlignment = Alignment.Center) {
            if (icon != null) {
                Text(
                    text = icon,
                    fontSize = 24.sp,
                )
            } else {
                Icon(
                    imageVector = Icons.Default.Mood,
                    contentDescription = "Add page icon",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp),
                )
            }
        }
    }
}

private val QUICK_EMOJI_ICONS = listOf(
    "\uD83C\uDFE0", "\uD83D\uDCCB", "\uD83D\uDCCC", "\u2705", "\uD83D\uDED2", "\uD83D\uDCC5", "\uD83D\uDCA1", "\uD83D\uDEE0\uFE0F",
    "\u2708\uFE0F", "\uD83C\uDF84", "\uD83C\uDF81", "\uD83C\uDF7D\uFE0F", "\uD83D\uDE97", "\uD83D\uDCB0", "\uD83C\uDFE5", "\uD83D\uDCDA",
    "\uD83D\uDCBB", "\uD83C\uDFAF", "\uD83C\uDF31", "\uD83D\uDC3E", "\u2764\uFE0F", "\u2B50\uFE0F", "\uD83D\uDD25", "\uD83C\uDF89",
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NoteEmojiIconPickerDialog(
    currentIcon: String?,
    onSelectIcon: (String?) -> Unit,
    onDismiss: () -> Unit,
) {
    var customInput by remember(currentIcon) { mutableStateOf("") }
    var errorText by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Page Icon") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = customInput,
                    onValueChange = { next ->
                        customInput = next
                        errorText = null
                        val trimmed = next.trim()
                        if (trimmed.isNotEmpty() && NoteDocument.isEmoji(trimmed)) {
                            onSelectIcon(trimmed)
                        }
                    },
                    label = { Text("Enter any emoji") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(
                        onDone = {
                            val trimmed = customInput.trim()
                            if (NoteDocument.isEmoji(trimmed)) {
                                onSelectIcon(trimmed)
                            } else {
                                errorText = "Enter a single emoji."
                            }
                        },
                    ),
                    isError = errorText != null,
                    supportingText = errorText?.let { { Text(it) } },
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("emoji-picker-input"),
                )

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    QUICK_EMOJI_ICONS.forEach { emoji ->
                        val selected = emoji == currentIcon
                        Surface(
                            shape = RoundedCornerShape(8.dp),
                            color = if (selected) {
                                MaterialTheme.colorScheme.primaryContainer
                            } else {
                                MaterialTheme.colorScheme.surfaceContainerLow
                            },
                            modifier = Modifier
                                .size(42.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .clickable { onSelectIcon(emoji) }
                                .testTag("emoji-quick-$emoji"),
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Text(text = emoji, fontSize = 22.sp, textAlign = TextAlign.Center)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
        dismissButton = if (currentIcon != null) {
            {
                TextButton(
                    onClick = { onSelectIcon(null) },
                    modifier = Modifier.testTag("emoji-picker-remove"),
                ) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            }
        } else {
            null
        },
    )
}

@Composable
fun NotePropertiesSummaryHeader(
    document: NoteDocument,
    roster: HouseholdRoster?,
    autoHideKeys: List<String>,
    isReadOnly: Boolean,
    onExpand: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val items = remember(document.propertiesSource, roster, autoHideKeys) {
        NotePropertiesHelper.summaryItems(document, roster, autoHideKeys)
    }
    if (items.isEmpty()) return

    val summaryText = items.joinToString(" \u2022 ")
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        shape = RoundedCornerShape(10.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .then(
                if (!isReadOnly) {
                    Modifier.clickable(onClick = onExpand)
                } else {
                    Modifier
                }
            )
            .testTag("properties-summary-header"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = summaryText,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
            if (!isReadOnly) {
                Icon(
                    imageVector = Icons.Default.Tune,
                    contentDescription = "Edit properties",
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

@Composable
fun InlinePropertiesPanel(
    document: NoteDocument,
    roster: HouseholdRoster?,
    isReadOnly: Boolean,
    workspacePropertyKeys: List<String>,
    onPropertyChange: (NotePropertyChange) -> Unit,
    onCollapse: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    var errorMessage by remember { mutableStateOf<String?>(null) }

    fun applyChange(change: NotePropertyChange) {
        runCatching {
            onPropertyChange(change)
        }.onFailure { err ->
            errorMessage = err.message ?: "Couldn't change property."
        }
    }

    var datePickerTarget by remember { mutableStateOf<DatePickerRequest?>(null) }
    var timePickerTarget by remember { mutableStateOf<TimePickerRequest?>(null) }
    var draftKey by remember { mutableStateOf("") }
    var draftValue by remember { mutableStateOf("") }
    var draftDueDate by remember { mutableStateOf(LocalDate.now()) }
    var draftRangeStart by remember { mutableStateOf(LocalDate.now()) }
    var draftRangeEnd by remember { mutableStateOf(LocalDate.now()) }
    var draftRangeHasTime by remember { mutableStateOf(false) }
    var draftRangeStartTime by remember { mutableStateOf(LocalTime.of(9, 0)) }
    var draftRangeEndTime by remember { mutableStateOf(LocalTime.of(10, 0)) }
    var showKeySuggestions by remember { mutableStateOf(false) }

    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier
            .fillMaxWidth()
            .testTag("inline-properties-panel"),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = if (document.isContact) "Contact Details" else "Properties",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (onCollapse != null && !document.isContact) {
                    TextButton(
                        onClick = onCollapse,
                        modifier = Modifier.testTag("properties-collapse-button"),
                    ) {
                        Text("Hide")
                    }
                }
            }

            if (!document.canEditProperties) {
                Text(
                    text = "This note\u2019s properties can\u2019t be edited.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                if (document.isLocked && document.lockedBy != null) {
                    PropertyDisplayRow(
                        label = "Locked by",
                        value = NotePropertiesHelper.personLabel(document.lockedBy!!, roster),
                        modifier = Modifier.testTag("property-locked-by"),
                    )
                }

                val orderedCustom = remember(document.customProperties, document.isContact) {
                    if (!document.isContact) {
                        document.customProperties
                    } else {
                        val priority = listOf("role", "phone", "mobile", "tel", "email", "company", "address", "website", "url")
                        val byId = document.customProperties.associateBy { it.id }
                        val first = priority.mapNotNull { byId[it] }
                        val seenIds = first.mapTo(HashSet()) { it.id }
                        first + document.customProperties.filterNot { it.id in seenIds }
                    }
                }

                if (document.isContact) {
                    orderedCustom.forEach { prop ->
                        CustomPropertyRow(
                            property = prop,
                            isReadOnly = isReadOnly,
                            context = context,
                            onSave = { k, v -> applyChange(NotePropertyChange.Save(key = k, value = v, renaming = prop.key)) },
                            onDelete = { applyChange(NotePropertyChange.Remove(prop.key)) },
                        )
                    }
                }

                if (document.dueDate != null || !document.canEditDueDate) {
                    DatePropertyRow(
                        label = "Due",
                        date = document.dueDate,
                        canEdit = !isReadOnly && document.canEditDueDate,
                        onPickDate = {
                            datePickerTarget = DatePickerRequest.Due(document.dueDate ?: LocalDate.now())
                        },
                        onClear = { applyChange(NotePropertyChange.SetDueDate(null)) },
                        testTag = "property-row-due",
                    )
                }

                if (document.calendarDate != null || !document.canEditCalendarDate) {
                    DatePropertyRow(
                        label = "Date",
                        date = document.calendarDate,
                        canEdit = !isReadOnly && document.canEditCalendarDate,
                        onPickDate = {
                            datePickerTarget = DatePickerRequest.CalendarDate(document.calendarDate ?: LocalDate.now())
                        },
                        onClear = { applyChange(NotePropertyChange.SetCalendarDate(null)) },
                        testTag = "property-row-date",
                    )
                }

                if (document.dateRange != null || !document.canEditDateRange) {
                    val range = document.dateRange
                    DateRangePropertyRow(
                        range = range,
                        canEdit = !isReadOnly && document.canEditDateRange,
                        onPickStartDate = {
                            if (range != null) {
                                datePickerTarget = DatePickerRequest.RangeStart(range)
                            }
                        },
                        onPickEndDate = {
                            if (range != null) {
                                datePickerTarget = DatePickerRequest.RangeEnd(range)
                            }
                        },
                        onPickStartTime = {
                            if (range != null) {
                                timePickerTarget = TimePickerRequest.RangeStart(range)
                            }
                        },
                        onPickEndTime = {
                            if (range != null) {
                                timePickerTarget = TimePickerRequest.RangeEnd(range)
                            }
                        },
                        onToggleIncludeTime = { includeTime ->
                            if (range != null) {
                                val next = if (includeTime) {
                                    val st = LocalTime.of(9, 0)
                                    val et = if (range.effectiveEndDate == range.startDate) {
                                        LocalTime.of(10, 0)
                                    } else {
                                        LocalTime.of(17, 0)
                                    }
                                    WorkspaceDateRange(
                                        startDate = range.startDate,
                                        startTime = st,
                                        endDate = range.effectiveEndDate,
                                        endTime = et,
                                    )
                                } else {
                                    WorkspaceDateRange(
                                        startDate = range.startDate,
                                        startTime = null,
                                        endDate = range.effectiveEndDate,
                                        endTime = null,
                                    )
                                }
                                applyChange(NotePropertyChange.SetDateRange(next))
                            }
                        },
                        onClear = { applyChange(NotePropertyChange.SetDateRange(null)) },
                    )
                }

                if (document.assignedTo != null || !document.canEditPerson(NoteDocument.PersonField.ASSIGNED_TO)) {
                    PersonPropertyRow(
                        field = NoteDocument.PersonField.ASSIGNED_TO,
                        reference = document.assignedTo,
                        roster = roster,
                        canEdit = !isReadOnly && document.canEditPerson(NoteDocument.PersonField.ASSIGNED_TO),
                        onSelect = { ref ->
                            applyChange(NotePropertyChange.SetPerson(NoteDocument.PersonField.ASSIGNED_TO, ref))
                        },
                    )
                }

                if (document.createdBy != null || !document.canEditPerson(NoteDocument.PersonField.CREATED_BY)) {
                    PersonPropertyRow(
                        field = NoteDocument.PersonField.CREATED_BY,
                        reference = document.createdBy,
                        roster = roster,
                        canEdit = !isReadOnly && document.canEditPerson(NoteDocument.PersonField.CREATED_BY),
                        onSelect = { ref ->
                            applyChange(NotePropertyChange.SetPerson(NoteDocument.PersonField.CREATED_BY, ref))
                        },
                    )
                }

                if (!document.isContact) {
                    orderedCustom.forEach { prop ->
                        CustomPropertyRow(
                            property = prop,
                            isReadOnly = isReadOnly,
                            context = context,
                            onSave = { k, v -> applyChange(NotePropertyChange.Save(key = k, value = v, renaming = prop.key)) },
                            onDelete = { applyChange(NotePropertyChange.Remove(prop.key)) },
                        )
                    }
                }

                if (!isReadOnly) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    val suggestions = remember(document.propertiesSource, workspacePropertyKeys, draftKey) {
                        availablePropertySuggestions(document, workspacePropertyKeys, draftKey)
                    }
                    val draftKind = PropertyValueKind.classify(draftKey, draftValue)

                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(modifier = Modifier.weight(1f)) {
                                OutlinedTextField(
                                    value = draftKey,
                                    onValueChange = {
                                        draftKey = it
                                        showKeySuggestions = true
                                    },
                                    label = { Text("Add property") },
                                    placeholder = { Text("Property name") },
                                    singleLine = true,
                                    trailingIcon = if (suggestions.isNotEmpty()) {
                                        {
                                            IconButton(onClick = { showKeySuggestions = !showKeySuggestions }) {
                                                Icon(Icons.Default.ArrowDropDown, contentDescription = "Suggestions")
                                            }
                                        }
                                    } else {
                                        null
                                    },
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .testTag("property-draft-key"),
                                )
                                DropdownMenu(
                                    expanded = showKeySuggestions && suggestions.isNotEmpty(),
                                    onDismissRequest = { showKeySuggestions = false },
                                ) {
                                    suggestions.forEach { suggestion ->
                                        DropdownMenuItem(
                                            text = { Text(suggestion) },
                                            onClick = {
                                                showKeySuggestions = false
                                                when (PropertyValueKind.classify(suggestion)) {
                                                    PropertyValueKind.DUE -> {
                                                        applyChange(
                                                            NotePropertyChange.SetDueDate(
                                                                NoteDocument.formatISODate(LocalDate.now())
                                                            )
                                                        )
                                                        draftKey = ""
                                                        draftValue = ""
                                                    }
                                                    PropertyValueKind.DATE -> {
                                                        applyChange(
                                                            NotePropertyChange.SetCalendarDate(
                                                                NoteDocument.formatISODate(LocalDate.now())
                                                            )
                                                        )
                                                        draftKey = ""
                                                        draftValue = ""
                                                    }
                                                    PropertyValueKind.DATE_RANGE -> {
                                                        val today = LocalDate.now()
                                                        applyChange(
                                                            NotePropertyChange.SetDateRange(
                                                                WorkspaceDateRange(startDate = today, endDate = today)
                                                            )
                                                        )
                                                        draftKey = ""
                                                        draftValue = ""
                                                    }
                                                    else -> {
                                                        draftKey = suggestion
                                                    }
                                                }
                                            },
                                        )
                                    }
                                }
                            }
                        }

                        if (draftKey.trim().isNotEmpty()) {
                            when (draftKind) {
                                PropertyValueKind.DUE -> {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        OutlinedButton(
                                            onClick = { datePickerTarget = DatePickerRequest.DraftDue(draftDueDate) },
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Icon(Icons.Default.CalendarMonth, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.size(6.dp))
                                            Text(NoteDocument.formatISODate(draftDueDate))
                                        }
                                        Button(
                                            onClick = {
                                                applyChange(
                                                    NotePropertyChange.SetDueDate(NoteDocument.formatISODate(draftDueDate))
                                                )
                                                draftKey = ""
                                                draftValue = ""
                                            },
                                            modifier = Modifier.testTag("property-draft-save"),
                                        ) {
                                            Text("Add")
                                        }
                                    }
                                }
                                PropertyValueKind.DATE -> {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        OutlinedButton(
                                            onClick = { datePickerTarget = DatePickerRequest.DraftDate(draftDueDate) },
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Icon(Icons.Default.CalendarMonth, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.size(6.dp))
                                            Text(NoteDocument.formatISODate(draftDueDate))
                                        }
                                        Button(
                                            onClick = {
                                                applyChange(
                                                    NotePropertyChange.SetCalendarDate(NoteDocument.formatISODate(draftDueDate))
                                                )
                                                draftKey = ""
                                                draftValue = ""
                                            },
                                            modifier = Modifier.testTag("property-draft-save"),
                                        ) {
                                            Text("Add")
                                        }
                                    }
                                }
                                PropertyValueKind.DATE_RANGE -> {
                                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            OutlinedButton(
                                                onClick = {
                                                    datePickerTarget = DatePickerRequest.DraftRangeStart(draftRangeStart)
                                                },
                                                modifier = Modifier.weight(1f),
                                            ) {
                                                Text("Start: ${NoteDocument.formatISODate(draftRangeStart)}")
                                            }
                                            OutlinedButton(
                                                onClick = {
                                                    datePickerTarget = DatePickerRequest.DraftRangeEnd(draftRangeEnd)
                                                },
                                                modifier = Modifier.weight(1f),
                                            ) {
                                                Text("End: ${NoteDocument.formatISODate(draftRangeEnd)}")
                                            }
                                        }
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.SpaceBetween,
                                        ) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            ) {
                                                Text("Include time", style = MaterialTheme.typography.bodySmall)
                                                Switch(
                                                    checked = draftRangeHasTime,
                                                    onCheckedChange = { draftRangeHasTime = it },
                                                )
                                            }
                                            Button(
                                                onClick = {
                                                    val range = WorkspaceDateRange(
                                                        startDate = draftRangeStart,
                                                        startTime = if (draftRangeHasTime) draftRangeStartTime else null,
                                                        endDate = maxOf(draftRangeStart, draftRangeEnd),
                                                        endTime = if (draftRangeHasTime) draftRangeEndTime else null,
                                                    )
                                                    applyChange(NotePropertyChange.SetDateRange(range))
                                                    draftKey = ""
                                                    draftValue = ""
                                                },
                                                modifier = Modifier.testTag("property-draft-save"),
                                            ) {
                                                Text("Add")
                                            }
                                        }
                                    }
                                }
                                PropertyValueKind.PERSON_ASSIGNED_TO, PropertyValueKind.PERSON_CREATED_BY -> {
                                    val field = if (draftKind == PropertyValueKind.PERSON_CREATED_BY) {
                                        NoteDocument.PersonField.CREATED_BY
                                    } else {
                                        NoteDocument.PersonField.ASSIGNED_TO
                                    }
                                    PersonChoiceRow(
                                        roster = roster,
                                        currentReference = null,
                                        onSelect = { ref ->
                                            if (ref != null) {
                                                applyChange(NotePropertyChange.SetPerson(field, ref))
                                                draftKey = ""
                                                draftValue = ""
                                            }
                                        },
                                    )
                                }
                                PropertyValueKind.PHONE, PropertyValueKind.EMAIL, PropertyValueKind.URL, PropertyValueKind.TEXT -> {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        OutlinedTextField(
                                            value = draftValue,
                                            onValueChange = { draftValue = it },
                                            label = { Text("Value") },
                                            singleLine = true,
                                            keyboardOptions = KeyboardOptions(
                                                keyboardType = when (draftKind) {
                                                    PropertyValueKind.PHONE -> KeyboardType.Phone
                                                    PropertyValueKind.EMAIL -> KeyboardType.Email
                                                    PropertyValueKind.URL -> KeyboardType.Uri
                                                    else -> KeyboardType.Text
                                                },
                                                capitalization = when (draftKind) {
                                                    PropertyValueKind.PHONE,
                                                    PropertyValueKind.EMAIL,
                                                    PropertyValueKind.URL -> KeyboardCapitalization.None
                                                    else -> KeyboardCapitalization.Sentences
                                                },
                                                imeAction = ImeAction.Done,
                                            ),
                                            modifier = Modifier
                                                .weight(1f)
                                                .testTag("property-draft-value"),
                                        )
                                        IconButton(
                                            onClick = {
                                                val key = canonicalCustomKey(draftKey.trim())
                                                if (key.isNotEmpty()) {
                                                    applyChange(NotePropertyChange.Save(key, draftValue.trim()))
                                                    draftKey = ""
                                                    draftValue = ""
                                                }
                                            },
                                            modifier = Modifier.testTag("property-draft-save"),
                                        ) {
                                            Icon(Icons.Default.Check, contentDescription = "Save property")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    val activeDateRequest = datePickerTarget
    if (activeDateRequest != null) {
        IsoDatePickerDialog(
            initialDate = activeDateRequest.initialDate,
            onConfirm = { picked ->
                datePickerTarget = null
                val iso = NoteDocument.formatISODate(picked)
                when (activeDateRequest) {
                    is DatePickerRequest.Due -> applyChange(NotePropertyChange.SetDueDate(iso))
                    is DatePickerRequest.CalendarDate -> applyChange(NotePropertyChange.SetCalendarDate(iso))
                    is DatePickerRequest.RangeStart -> {
                        val current = activeDateRequest.range
                        val end = maxOf(picked, current.effectiveEndDate)
                        applyChange(
                            NotePropertyChange.SetDateRange(
                                WorkspaceDateRange(
                                    startDate = picked,
                                    startTime = current.startTime,
                                    endDate = end,
                                    endTime = current.endTime,
                                )
                            )
                        )
                    }
                    is DatePickerRequest.RangeEnd -> {
                        val current = activeDateRequest.range
                        val clamped = maxOf(picked, current.startDate)
                        applyChange(
                            NotePropertyChange.SetDateRange(
                                WorkspaceDateRange(
                                    startDate = current.startDate,
                                    startTime = current.startTime,
                                    endDate = clamped,
                                    endTime = current.endTime,
                                )
                            )
                        )
                    }
                    is DatePickerRequest.DraftDue, is DatePickerRequest.DraftDate -> {
                        draftDueDate = picked
                    }
                    is DatePickerRequest.DraftRangeStart -> {
                        draftRangeStart = picked
                        if (draftRangeEnd < picked) draftRangeEnd = picked
                    }
                    is DatePickerRequest.DraftRangeEnd -> {
                        draftRangeEnd = maxOf(picked, draftRangeStart)
                    }
                }
            },
            onDismiss = { datePickerTarget = null },
        )
    }

    val activeTimeRequest = timePickerTarget
    if (activeTimeRequest != null) {
        RangeTimePickerDialog(
            initialTime = activeTimeRequest.initialTime,
            onConfirm = { picked ->
                timePickerTarget = null
                val current = activeTimeRequest.range
                val next = when (activeTimeRequest) {
                    is TimePickerRequest.RangeStart -> {
                        val endTime = if (current.effectiveEndDate == current.startDate &&
                            (current.endTime ?: LocalTime.of(23, 59)) < picked
                        ) {
                            picked
                        } else {
                            current.endTime
                        }
                        WorkspaceDateRange(
                            startDate = current.startDate,
                            startTime = picked,
                            endDate = current.effectiveEndDate,
                            endTime = endTime,
                        )
                    }
                    is TimePickerRequest.RangeEnd -> {
                        val startTime = current.startTime ?: LocalTime.MIDNIGHT
                        val clampedEnd = if (current.effectiveEndDate == current.startDate && picked < startTime) {
                            startTime
                        } else {
                            picked
                        }
                        WorkspaceDateRange(
                            startDate = current.startDate,
                            startTime = current.startTime,
                            endDate = current.effectiveEndDate,
                            endTime = clampedEnd,
                        )
                    }
                }
                applyChange(NotePropertyChange.SetDateRange(next))
            },
            onDismiss = { timePickerTarget = null },
        )
    }

    if (errorMessage != null) {
        AlertDialog(
            onDismissRequest = { errorMessage = null },
            title = { Text("Couldn\u2019t change property") },
            text = { Text(errorMessage!!) },
            confirmButton = {
                TextButton(onClick = { errorMessage = null }) {
                    Text("OK")
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NotePropertiesSheet(
    document: NoteDocument,
    roster: HouseholdRoster?,
    isReadOnly: Boolean,
    workspacePropertyKeys: List<String>,
    onPropertyChange: (NotePropertyChange) -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "Properties",
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                TextButton(onClick = onDismiss) {
                    Text("Done")
                }
            }
            InlinePropertiesPanel(
                document = document,
                roster = roster,
                isReadOnly = isReadOnly,
                workspacePropertyKeys = workspacePropertyKeys,
                onPropertyChange = onPropertyChange,
                onCollapse = null,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageSettingsSheet(
    notePath: String,
    noteTitle: String,
    document: NoteDocument,
    roster: HouseholdRoster?,
    displayName: String,
    canViewChanges: Boolean,
    onToggleLock: () -> Unit,
    onOpenProperties: () -> Unit,
    onOpenChanges: () -> Unit,
    onOpenQuickActions: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    onOpenViews: (() -> Unit)? = null,
) {
    val canUnlockOrLock = remember(document.propertiesSource, roster, displayName) {
        document.canBeUnlocked(roster?.asRosterLookup(), displayName)
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        modifier = Modifier.testTag("page-settings-sheet"),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 24.dp),
        ) {
            Text(
                text = "Page Settings",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
            )
            Text(
                text = noteTitle.ifBlank { notePath },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 2.dp),
            )
            Spacer(Modifier.height(8.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            ListItem(
                headlineContent = { Text("Properties") },
                supportingContent = { Text("Due dates, assignees, and custom fields") },
                leadingContent = { Icon(Icons.Default.Tune, contentDescription = null) },
                trailingContent = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                modifier = Modifier
                    .clickable {
                        onDismiss()
                        onOpenProperties()
                    }
                    .testTag("page-settings-properties"),
            )

            if (onOpenViews != null) {
                ListItem(
                    headlineContent = { Text("Views") },
                    trailingContent = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                    modifier = Modifier.clickable {
                        onDismiss()
                        onOpenViews()
                    }.testTag("page-settings-views"),
                )
            }

            if (onOpenQuickActions != null) {
                ListItem(
                    headlineContent = { Text("Quick Actions") },
                    trailingContent = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                    modifier = Modifier.clickable {
                        onDismiss()
                        onOpenQuickActions()
                    }.testTag("page-settings-quick-actions"),
                )
            }

            if (canViewChanges) {
                ListItem(
                    headlineContent = { Text("Changes") },
                    supportingContent = { Text("Version history and restore") },
                    leadingContent = { Icon(Icons.Default.History, contentDescription = null) },
                    trailingContent = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                    modifier = Modifier
                        .clickable {
                            onDismiss()
                            onOpenChanges()
                        }
                        .testTag("page-settings-changes"),
                )
            }

            if (canUnlockOrLock) {
                ListItem(
                    headlineContent = { Text(if (document.isLocked) "Unlock" else "Lock") },
                    supportingContent = {
                        Text(
                            if (document.isLocked) {
                                "Allow edits and checklist changes again"
                            } else {
                                "Make this page read-only for everyone else"
                            }
                        )
                    },
                    leadingContent = {
                        Icon(
                            imageVector = if (document.isLocked) Icons.Default.LockOpen else Icons.Default.Lock,
                            contentDescription = null,
                        )
                    },
                    modifier = Modifier
                        .clickable {
                            onToggleLock()
                            onDismiss()
                        }
                        .testTag("page-settings-lock-toggle"),
                )
            } else if (document.isLocked) {
                val locker = document.lockedBy?.let { NotePropertiesHelper.personLabel(it, roster) }
                ListItem(
                    headlineContent = { Text("Locked") },
                    supportingContent = {
                        Text(
                            if (locker != null) {
                                "Locked by $locker. Only they can unlock it."
                            } else {
                                "Only the member who locked this note can unlock it."
                            }
                        )
                    },
                    leadingContent = { Icon(Icons.Default.Lock, contentDescription = null) },
                    modifier = Modifier.testTag("page-settings-locked-info"),
                )
            }
        }
    }
}

@Composable
private fun PropertyDisplayRow(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.widthIn(min = 96.dp, max = 128.dp),
        )
        Text(
            text = value,
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun DatePropertyRow(
    label: String,
    date: LocalDate?,
    canEdit: Boolean,
    onPickDate: () -> Unit,
    onClear: () -> Unit,
    testTag: String,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .testTag(testTag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.widthIn(min = 96.dp, max = 128.dp),
        )
        if (date != null) {
            if (canEdit) {
                OutlinedButton(
                    onClick = onPickDate,
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.Default.CalendarMonth, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.size(6.dp))
                    Text(NoteDocument.formatISODate(date))
                }
                IconButton(onClick = onClear) {
                    Icon(Icons.Default.Close, contentDescription = "Remove $label", modifier = Modifier.size(18.dp))
                }
            } else {
                Text(
                    text = NoteDocument.formatISODate(date),
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.weight(1f),
                )
            }
        } else {
            Text(
                text = "Can\u2019t edit",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
        }
    }
}

@Composable
private fun DateRangePropertyRow(
    range: WorkspaceDateRange?,
    canEdit: Boolean,
    onPickStartDate: () -> Unit,
    onPickEndDate: () -> Unit,
    onPickStartTime: () -> Unit,
    onPickEndTime: () -> Unit,
    onToggleIncludeTime: (Boolean) -> Unit,
    onClear: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("property-row-date-range"),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = "Date range",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.widthIn(min = 96.dp, max = 128.dp),
            )
            if (range == null) {
                Text(
                    text = "Can\u2019t edit",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
            } else if (!canEdit) {
                Text(
                    text = NotePropertiesHelper.formatDateRangeSummary(range),
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Text(
                    text = NotePropertiesHelper.formatDateRangeSummary(range),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onClear) {
                    Icon(Icons.Default.Close, contentDescription = "Remove Date range", modifier = Modifier.size(18.dp))
                }
            }
        }
        if (range != null && canEdit) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedButton(onClick = onPickStartDate, modifier = Modifier.weight(1f)) {
                    Text(NoteDocument.formatISODate(range.startDate), maxLines = 1)
                }
                OutlinedButton(onClick = onPickEndDate, modifier = Modifier.weight(1f)) {
                    Text(NoteDocument.formatISODate(range.effectiveEndDate), maxLines = 1)
                }
            }
            if (range.hasTime) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedButton(onClick = onPickStartTime, modifier = Modifier.weight(1f)) {
                        Text((range.startTime ?: LocalTime.MIDNIGHT).toString().take(5))
                    }
                    OutlinedButton(onClick = onPickEndTime, modifier = Modifier.weight(1f)) {
                        Text((range.endTime ?: LocalTime.of(23, 59)).toString().take(5))
                    }
                }
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text("Include time", style = MaterialTheme.typography.bodySmall)
                Switch(
                    checked = range.hasTime,
                    onCheckedChange = onToggleIncludeTime,
                )
            }
        }
    }
}

@Composable
private fun PersonPropertyRow(
    field: NoteDocument.PersonField,
    reference: String?,
    roster: HouseholdRoster?,
    canEdit: Boolean,
    onSelect: (String?) -> Unit,
) {
    val labelText = reference?.let { NotePropertiesHelper.personLabel(it, roster) }
    val testKey = if (field == NoteDocument.PersonField.CREATED_BY) "created-by" else "assigned-to"

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("property-row-$testKey"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = field.rawValue,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.widthIn(min = 96.dp, max = 128.dp),
        )
        if (!canEdit) {
            Text(
                text = labelText ?: "Not set",
                style = MaterialTheme.typography.bodyMedium,
                color = if (labelText == null) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
        } else {
            Box(modifier = Modifier.weight(1f)) {
                PersonChoiceRow(
                    roster = roster,
                    currentReference = reference,
                    onSelect = onSelect,
                )
            }
            if (reference != null) {
                IconButton(onClick = { onSelect(null) }) {
                    Icon(Icons.Default.Close, contentDescription = "Clear ${field.rawValue}", modifier = Modifier.size(18.dp))
                }
            }
        }
    }
}

@Composable
private fun PersonChoiceRow(
    roster: HouseholdRoster?,
    currentReference: String?,
    onSelect: (String?) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val choices = roster?.choices.orEmpty()
    val currentLabel = currentReference?.let { NotePropertiesHelper.personLabel(it, roster) } ?: "Choose member"

    Box {
        OutlinedButton(
            onClick = { expanded = true },
            enabled = choices.isNotEmpty(),
            modifier = Modifier
                .fillMaxWidth()
                .testTag("person-picker-button"),
        ) {
            Icon(Icons.Default.Person, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.size(6.dp))
            Text(
                text = if (choices.isEmpty()) "Sync members to assign" else currentLabel,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Icon(Icons.Default.ArrowDropDown, contentDescription = null, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            choices.forEach { member ->
                val ref = member.reference(roster!!)
                val choiceTitle = member.choiceLabel(roster)
                val selected = currentReference != null &&
                    MemberReference.id(currentReference) == MemberReference.id(ref)
                DropdownMenuItem(
                    text = {
                        Text(
                            text = choiceTitle,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                        )
                    },
                    trailingIcon = if (selected) {
                        { Icon(Icons.Default.Check, contentDescription = null) }
                    } else {
                        null
                    },
                    onClick = {
                        expanded = false
                        onSelect(ref)
                    },
                )
            }
        }
    }
}

@Composable
private fun CustomPropertyRow(
    property: FrontmatterProperty,
    isReadOnly: Boolean,
    context: Context,
    onSave: (key: String, value: String) -> Unit,
    onDelete: () -> Unit,
) {
    var draftValue by remember(property.key, property.value) { mutableStateOf(property.value) }
    val kind = remember(property.key, draftValue) { PropertyValueKind.classify(property.key, draftValue) }
    val displayKey = remember(property.key) {
        if (property.key == property.key.lowercase(Locale.ROOT) && property.key.isNotEmpty()) {
            property.key.replaceFirstChar { it.uppercaseChar() }
        } else {
            property.key
        }
    }

    val choices = LocalQuickActionPropertyChoices.current[property.id].orEmpty()
    var showChoices by remember(property.id) { mutableStateOf(false) }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("property-row-${property.id}"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = displayKey,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.widthIn(min = 84.dp, max = 112.dp),
        )
        if (isReadOnly) {
            Text(
                text = property.value.ifBlank { "Empty" },
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.weight(1f),
            )
        } else if (choices.isNotEmpty()) {
            Box(modifier = Modifier.weight(1f)) {
                TextButton(onClick = { showChoices = true }, modifier = Modifier.testTag("property-choices-${property.id}")) {
                    Text(property.value.ifBlank { "Choose value" })
                }
                DropdownMenu(expanded = showChoices, onDismissRequest = { showChoices = false }) {
                    for (choice in choices) {
                        DropdownMenuItem(text = { Text(choice) }, onClick = {
                            showChoices = false
                            onSave(property.key, choice)
                        })
                    }
                }
            }
        } else {
            OutlinedTextField(
                value = draftValue,
                onValueChange = { draftValue = it },
                singleLine = true,
                keyboardOptions = KeyboardOptions(
                    keyboardType = when (kind) {
                        PropertyValueKind.PHONE -> KeyboardType.Phone
                        PropertyValueKind.EMAIL -> KeyboardType.Email
                        PropertyValueKind.URL -> KeyboardType.Uri
                        else -> KeyboardType.Text
                    },
                    imeAction = ImeAction.Done,
                ),
                keyboardActions = KeyboardActions(
                    onDone = {
                        if (draftValue.trim() != property.value) {
                            onSave(property.key, draftValue.trim())
                        }
                    },
                ),
                trailingIcon = if (draftValue.trim() != property.value) {
                    {
                        IconButton(onClick = { onSave(property.key, draftValue.trim()) }) {
                            Icon(Icons.Default.Check, contentDescription = "Save ${property.key}")
                        }
                    }
                } else {
                    null
                },
                modifier = Modifier
                    .weight(1f)
                    .testTag("property-value-${property.id}"),
            )
        }

        val trimmed = draftValue.trim()
        when (kind) {
            PropertyValueKind.PHONE -> {
                if (ContactMessagingUri.call(trimmed) != null) {
                    IconButton(
                        onClick = { ContactMessagingUri.launchDial(context, trimmed) },
                        modifier = Modifier
                            .size(36.dp)
                            .testTag("property-call-${property.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Phone,
                            contentDescription = "Call $trimmed",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    IconButton(
                        onClick = { ContactMessagingUri.launchSms(context, trimmed) },
                        modifier = Modifier
                            .size(36.dp)
                            .testTag("property-sms-${property.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Sms,
                            contentDescription = "Message $trimmed",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            }
            PropertyValueKind.EMAIL -> {
                if (ContactMessagingUri.email(trimmed) != null) {
                    IconButton(
                        onClick = { ContactMessagingUri.launchEmail(context, trimmed) },
                        modifier = Modifier
                            .size(36.dp)
                            .testTag("property-email-${property.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Email,
                            contentDescription = "Email $trimmed",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            }
            PropertyValueKind.URL -> {
                if (ContactMessagingUri.web(trimmed) != null) {
                    IconButton(
                        onClick = { ContactMessagingUri.launchWeb(context, trimmed) },
                        modifier = Modifier
                            .size(36.dp)
                            .testTag("property-url-${property.id}"),
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = "Open $trimmed",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            }
            else -> Unit
        }

        if (!isReadOnly) {
            IconButton(
                onClick = onDelete,
                modifier = Modifier
                    .size(32.dp)
                    .testTag("property-remove-${property.id}"),
            ) {
                Icon(
                    imageVector = Icons.Default.Close,
                    contentDescription = "Remove ${property.key}",
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

private sealed interface DatePickerRequest {
    val initialDate: LocalDate

    data class Due(override val initialDate: LocalDate) : DatePickerRequest
    data class CalendarDate(override val initialDate: LocalDate) : DatePickerRequest
    data class RangeStart(val range: WorkspaceDateRange) : DatePickerRequest {
        override val initialDate: LocalDate get() = range.startDate
    }
    data class RangeEnd(val range: WorkspaceDateRange) : DatePickerRequest {
        override val initialDate: LocalDate get() = range.effectiveEndDate
    }
    data class DraftDue(override val initialDate: LocalDate) : DatePickerRequest
    data class DraftDate(override val initialDate: LocalDate) : DatePickerRequest
    data class DraftRangeStart(override val initialDate: LocalDate) : DatePickerRequest
    data class DraftRangeEnd(override val initialDate: LocalDate) : DatePickerRequest
}

private sealed interface TimePickerRequest {
    val range: WorkspaceDateRange
    val initialTime: LocalTime

    data class RangeStart(override val range: WorkspaceDateRange) : TimePickerRequest {
        override val initialTime: LocalTime get() = range.startTime ?: LocalTime.of(9, 0)
    }
    data class RangeEnd(override val range: WorkspaceDateRange) : TimePickerRequest {
        override val initialTime: LocalTime get() = range.endTime ?: LocalTime.of(10, 0)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun IsoDatePickerDialog(
    initialDate: LocalDate,
    onConfirm: (LocalDate) -> Unit,
    onDismiss: () -> Unit,
) {
    val initialMillis = remember(initialDate) {
        initialDate.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    }
    val pickerState = rememberDatePickerState(initialSelectedDateMillis = initialMillis)

    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(
                onClick = {
                    val millis = pickerState.selectedDateMillis
                    val date = if (millis != null) {
                        Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate()
                    } else {
                        initialDate
                    }
                    onConfirm(date)
                },
            ) {
                Text("OK")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
    ) {
        DatePicker(state = pickerState)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RangeTimePickerDialog(
    initialTime: LocalTime,
    onConfirm: (LocalTime) -> Unit,
    onDismiss: () -> Unit,
) {
    val state = rememberTimePickerState(
        initialHour = initialTime.hour,
        initialMinute = initialTime.minute,
        is24Hour = true,
    )
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Select Time") },
        text = { TimePicker(state = state) },
        confirmButton = {
            TextButton(onClick = { onConfirm(LocalTime.of(state.hour, state.minute)) }) {
                Text("OK")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
    )
}

private fun availablePropertySuggestions(
    document: NoteDocument,
    workspacePropertyKeys: List<String>,
    query: String,
): List<String> {
    val existing = document.customProperties.mapTo(HashSet()) { it.id }
    if (document.dueDate != null) existing.add("due")
    if (document.calendarDate != null) existing.add("date")
    if (document.dateRange != null) existing.add("date-range")
    if (document.assignedTo != null) existing.add("assigned to")
    if (document.createdBy != null) existing.add("created by")

    val builtIn = if (document.isContact) {
        listOf("Role", "Phone", "Email", "Company", "Address", "Website", "Date", "Due", "date-range", "Assigned to", "Created by")
    } else {
        listOf("Date", "Due", "date-range", "Assigned to", "Created by", "Status", "Role", "Phone", "Email")
    }

    val combined = mutableListOf<String>()
    val seen = existing.toMutableSet()
    for (k in workspacePropertyKeys + builtIn) {
        val norm = k.trim().lowercase(Locale.ROOT)
        if (norm.isNotEmpty() && seen.add(norm)) {
            combined.add(k)
        }
    }
    val trimmedQuery = query.trim()
    val filtered = if (trimmedQuery.isEmpty()) {
        combined
    } else {
        combined.filter { it.contains(trimmedQuery, ignoreCase = true) }
    }
    return filtered.sortedWith(String.CASE_INSENSITIVE_ORDER)
}

private fun canonicalCustomKey(rawKey: String): String {
    val lower = rawKey.lowercase(Locale.ROOT)
    return if (lower in setOf("role", "phone", "email", "address", "company", "website", "url")) {
        lower
    } else {
        rawKey
    }
}
