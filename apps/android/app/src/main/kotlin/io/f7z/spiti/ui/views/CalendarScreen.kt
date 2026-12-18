package io.f7z.spiti.ui.views

import android.content.Context
import android.content.Intent
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import io.f7z.spiti.domain.views.CalendarAgendaSection
import io.f7z.spiti.domain.views.CalendarDateGrid
import io.f7z.spiti.domain.views.CalendarViewLayout
import io.f7z.spiti.domain.views.IcsExporter
import io.f7z.spiti.domain.views.ViewStickyRetention
import io.f7z.spiti.domain.views.WorkspaceCalendarItem
import io.f7z.spiti.domain.views.WorkspaceCalendarItemKind
import io.f7z.spiti.domain.views.WorkspaceCalendarSnapshot
import io.f7z.spiti.ui.theme.SpitiColors
import java.io.File
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.WeekFields
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

suspend fun exportCalendarIcs(
    context: Context,
    items: List<WorkspaceCalendarItem>,
    viewTitle: String,
    groupId: String?,
): Result<File> = try {
    val (file, filename) = withContext(Dispatchers.IO) {
        val bytes = IcsExporter.export(items = items, viewTitle = viewTitle, groupId = groupId)
            ?: error("No calendar items to export.")
        val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
        val suggestedName = IcsExporter.suggestedFilename(viewTitle)
        val outFile = File(exportDir, suggestedName)
        outFile.writeBytes(bytes)
        outFile to suggestedName
    }

    withContext(Dispatchers.Main.immediate) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val sendIntent = Intent(Intent.ACTION_SEND).apply {
            type = "text/calendar"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, filename)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(sendIntent, "Export Calendar (.ics)").apply {
            if (context !is android.app.Activity) {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        }
        context.startActivity(chooser)
    }
    Result.success(file)
} catch (c: CancellationException) {
    throw c
} catch (t: Throwable) {
    Result.failure(t)
}

@Composable
fun CalendarScreen(
    items: List<WorkspaceCalendarItem>,
    nonMatchingItemIds: Set<String> = emptySet(),
    hasFilters: Boolean = false,
    layout: CalendarViewLayout,
    onLayoutChange: (CalendarViewLayout) -> Unit,
    viewTitle: String = "Calendar",
    groupId: String? = null,
    statusMessage: String? = null,
    embeddedInView: Boolean = false,
    onOpenPage: (String) -> Unit,
    onShowMessage: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val zoneId = remember { ZoneId.systemDefault() }
    val today = LocalDate.now(zoneId)
    val firstDayOfWeek = remember { WeekFields.of(Locale.getDefault()).firstDayOfWeek }

    var selectedDate by remember { mutableStateOf(today) }
    var showingDayInspector by remember { mutableStateOf(false) }

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val isExpandedLayout = maxWidth >= 600.dp
        val isCompact = maxWidth < 460.dp

        Column(modifier = Modifier.fillMaxSize()) {
            if (!statusMessage.isNullOrBlank()) {
                CalendarStatusBanner(statusMessage)
            }

            CalendarControlsHeader(
                selectedDate = selectedDate,
                today = today,
                layout = layout,
                items = items,
                hasFilters = hasFilters,
                firstDayOfWeek = firstDayOfWeek,
                zoneId = zoneId,
                isCompact = isCompact,
                onLayoutChange = onLayoutChange,
                onStepPeriod = { delta ->
                    selectedDate = CalendarDateGrid.shifted(selectedDate, layout, delta)
                },
                onJumpToday = {
                    selectedDate = today
                },
                onJumpToDate = { target ->
                    selectedDate = target
                },
                onExportIcs = {
                    scope.launch {
                        exportCalendarIcs(context, items, viewTitle, groupId)
                            .onFailure { err ->
                                onShowMessage?.invoke(err.message ?: "Couldn't export .ics file.")
                            }
                    }
                },
            )

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
                Box(modifier = Modifier.weight(1f).fillMaxHeight()) {
                    when (layout) {
                        CalendarViewLayout.MONTH -> {
                            MonthCalendarPane(
                                selectedDate = selectedDate,
                                today = today,
                                firstDayOfWeek = firstDayOfWeek,
                                items = items,
                                nonMatchingItemIds = nonMatchingItemIds,
                                isExpandedLayout = isExpandedLayout,
                                zoneId = zoneId,
                                onSelectDay = { day ->
                                    selectedDate = day
                                    if (isExpandedLayout) {
                                        showingDayInspector = true
                                    }
                                },
                                onOpenPage = onOpenPage,
                            )
                        }

                        CalendarViewLayout.AGENDA -> {
                            AgendaCalendarPane(
                                items = items,
                                nonMatchingItemIds = nonMatchingItemIds,
                                hasFilters = hasFilters,
                                today = today,
                                zoneId = zoneId,
                                onOpenPage = onOpenPage,
                            )
                        }
                    }
                }

                if (isExpandedLayout && showingDayInspector && layout != CalendarViewLayout.AGENDA) {
                    VerticalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    DayInspectorPanel(
                        day = selectedDate,
                        today = today,
                        items = items.filter { it.spansDay(selectedDate, zoneId) },
                        nonMatchingItemIds = nonMatchingItemIds,
                        zoneId = zoneId,
                        onClose = { showingDayInspector = false },
                        onOpenPage = onOpenPage,
                        modifier = Modifier
                            .width(300.dp)
                            .fillMaxHeight()
                            .testTag("calendar-day-inspector"),
                    )
                }
            }
        }
    }
}

@Composable
private fun CalendarStatusBanner(message: String) {
    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("calendar-status-banner"),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(
                imageVector = Icons.Default.Warning,
                contentDescription = null,
                tint = SpitiColors.WarningLight,
                modifier = Modifier.size(16.dp),
            )
            Text(text = message, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun CalendarControlsHeader(
    selectedDate: LocalDate,
    today: LocalDate,
    layout: CalendarViewLayout,
    items: List<WorkspaceCalendarItem>,
    hasFilters: Boolean,
    firstDayOfWeek: DayOfWeek,
    zoneId: ZoneId,
    isCompact: Boolean,
    onLayoutChange: (CalendarViewLayout) -> Unit,
    onStepPeriod: (Int) -> Unit,
    onJumpToday: () -> Unit,
    onJumpToDate: (LocalDate) -> Unit,
    onExportIcs: () -> Unit,
) {
    val visibleRange = remember(selectedDate, layout, firstDayOfWeek, zoneId) {
        when (layout) {
            CalendarViewLayout.MONTH -> {
                val days = CalendarDateGrid.monthGridDays(selectedDate, firstDayOfWeek)
                val s = days.first().atStartOfDay(zoneId).toInstant().toEpochMilli()
                val e = days.last().plusDays(1).atStartOfDay(zoneId).toInstant().toEpochMilli()
                s to e
            }
            CalendarViewLayout.AGENDA -> null
        }
    }
    val nearestOutside = remember(visibleRange, items, selectedDate, zoneId) {
        val range = visibleRange ?: return@remember null
        val visibleItems = WorkspaceCalendarSnapshot.itemsOverlapping(range.first, range.second, items, zoneId)
        if (visibleItems.isNotEmpty() || items.isEmpty()) return@remember null
        WorkspaceCalendarSnapshot.nearestItemDate(selectedDate, items, zoneId)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (layout != CalendarViewLayout.AGENDA) {
                Text(
                    text = CalendarDateGrid.periodTitle(selectedDate, layout, firstDayOfWeek),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("calendar-period-title"),
                )
            } else {
                Text(
                    text = if (items.isEmpty()) {
                        if (hasFilters) "No matching events" else "No scheduled items"
                    } else {
                        "${items.size} scheduled"
                    },
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("calendar-period-title"),
                )
            }

            if (layout != CalendarViewLayout.AGENDA) {
                IconButton(
                    onClick = { onStepPeriod(-1) },
                    modifier = Modifier.testTag("calendar-prev-period"),
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.KeyboardArrowLeft,
                        contentDescription = "Previous",
                    )
                }
                IconButton(
                    onClick = { onStepPeriod(1) },
                    modifier = Modifier.testTag("calendar-next-period"),
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                        contentDescription = "Next",
                    )
                }
            }

            TextButton(
                onClick = onJumpToday,
                enabled = selectedDate != today,
                modifier = Modifier.testTag("calendar-today-button"),
            ) {
                Text("Today")
            }

            IconButton(
                onClick = onExportIcs,
                enabled = items.isNotEmpty(),
                modifier = Modifier.testTag("calendar-export-ics-button"),
            ) {
                Icon(
                    imageVector = Icons.Default.Share,
                    contentDescription = "Export .ics",
                )
            }
        }

        SingleChoiceSegmentedButtonRow(
            modifier = Modifier
                .fillMaxWidth()
                .testTag("calendar-layout-switcher"),
        ) {
            CalendarViewLayout.entries.forEachIndexed { index, mode ->
                SegmentedButton(
                    selected = layout == mode,
                    onClick = { onLayoutChange(mode) },
                    shape = SegmentedButtonDefaults.itemShape(
                        index = index,
                        count = CalendarViewLayout.entries.size,
                    ),
                    modifier = Modifier.testTag("calendar-layout-${mode.rawValue}"),
                ) {
                    Text(mode.label, maxLines = 1)
                }
            }
        }

        if (nearestOutside != null) {
            val fmt = remember { DateTimeFormatter.ofPattern("MMM d, yyyy", Locale.getDefault()) }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "No items in this month",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(
                    onClick = { onJumpToDate(nearestOutside) },
                    modifier = Modifier.testTag("calendar-jump-nearest-button"),
                ) {
                    Text("Jump to ${nearestOutside.format(fmt)}")
                }
            }
        } else if (items.isEmpty() && !isCompact) {
            Text(
                text = if (hasFilters) "No matching items" else "No dated notes or events",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("calendar-empty-status"),
            )
        }
    }
}

@Composable
private fun MonthCalendarPane(
    selectedDate: LocalDate,
    today: LocalDate,
    firstDayOfWeek: DayOfWeek,
    items: List<WorkspaceCalendarItem>,
    nonMatchingItemIds: Set<String>,
    isExpandedLayout: Boolean,
    zoneId: ZoneId,
    onSelectDay: (LocalDate) -> Unit,
    onOpenPage: (String) -> Unit,
) {
    val days = remember(selectedDate, firstDayOfWeek) {
        CalendarDateGrid.monthGridDays(selectedDate, firstDayOfWeek)
    }
    val buckets = remember(days, items, zoneId) {
        WorkspaceCalendarSnapshot.dayBuckets(days, items, zoneId)
    }
    val weekdays = remember(firstDayOfWeek) {
        CalendarDateGrid.weekdaySymbols(firstDayOfWeek)
    }
    val weeks = remember(days) { days.chunked(7) }
    val monthGridModifier = Modifier.fillMaxWidth()

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 6.dp),
        ) {
            weekdays.forEach { symbol ->
                Text(
                    text = symbol,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f),
                )
            }
        }

        if (isExpandedLayout) {
            Column(
                modifier = monthGridModifier
                    .weight(1f)
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                weeks.forEach { weekDays ->
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        weekDays.forEach { day ->
                            val isSelected = day == selectedDate
                            val isToday = day == today
                            val inCurrentMonth = day.month == selectedDate.month && day.year == selectedDate.year
                            val dayItems = buckets[day].orEmpty()

                            ExpandedMonthDayCell(
                                day = day,
                                isSelected = isSelected,
                                isToday = isToday,
                                inCurrentMonth = inCurrentMonth,
                                inDragHighlight = false,
                                items = dayItems,
                                nonMatchingItemIds = nonMatchingItemIds,
                                today = today,
                                zoneId = zoneId,
                                onPositioned = {},
                                onClick = { onSelectDay(day) },
                                onOpenPage = onOpenPage,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                        }
                    }
                }
            }
        } else {
            val selectedItems = buckets[selectedDate].orEmpty()
            Column(
                modifier = Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState()),
            ) {
                Column(
                    modifier = monthGridModifier.padding(horizontal = 8.dp, vertical = 4.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    weeks.forEach { weekDays ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            weekDays.forEach { day ->
                                val isSelected = day == selectedDate
                                val isToday = day == today
                                val inCurrentMonth = day.month == selectedDate.month && day.year == selectedDate.year
                                val dayItems = buckets[day].orEmpty()

                                CompactMonthDayCell(
                                    day = day,
                                    isSelected = isSelected,
                                    isToday = isToday,
                                    inCurrentMonth = inCurrentMonth,
                                    inDragHighlight = false,
                                    items = dayItems,
                                    today = today,
                                    zoneId = zoneId,
                                    onPositioned = {},
                                    onClick = { onSelectDay(day) },
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }

                HorizontalDivider(
                    color = MaterialTheme.colorScheme.outlineVariant,
                    modifier = Modifier.padding(top = 8.dp),
                )

                val dayHeaderFormatter = remember { DateTimeFormatter.ofPattern("EEEE, MMM d", Locale.getDefault()) }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = if (selectedDate == today) "Today · ${selectedDate.format(dayHeaderFormatter)}" else selectedDate.format(dayHeaderFormatter),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                }

                if (selectedItems.isEmpty()) {
                    Text(
                        text = "No events on this day",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    )
                } else {
                    Column(
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        selectedItems.forEach { item ->
                            CalendarItemCard(
                                item = item,
                                day = selectedDate,
                                today = today,
                                isNonMatching = item.id in nonMatchingItemIds,
                                zoneId = zoneId,
                                onClick = { onOpenPage(item.pagePath) },
                            )
                        }
                        Spacer(modifier = Modifier.height(16.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun CompactMonthDayCell(
    day: LocalDate,
    isSelected: Boolean,
    isToday: Boolean,
    inCurrentMonth: Boolean,
    inDragHighlight: Boolean,
    items: List<WorkspaceCalendarItem>,
    today: LocalDate,
    zoneId: ZoneId,
    onPositioned: (LayoutCoordinates) -> Unit,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val bgColor = when {
        inDragHighlight -> MaterialTheme.colorScheme.primaryContainer
        isSelected -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.7f)
        else -> MaterialTheme.colorScheme.surface
    }
    val borderColor = when {
        isToday -> MaterialTheme.colorScheme.primary
        isSelected -> MaterialTheme.colorScheme.outline
        else -> MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)
    }

    Column(
        modifier = modifier
            .height(52.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(bgColor)
            .border(1.dp, borderColor, RoundedCornerShape(10.dp))
            .onGloballyPositioned(onPositioned)
            .clickable(onClick = onClick)
            .padding(vertical = 4.dp)
            .testTag("calendar-day-cell-$day"),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Box(
            modifier = Modifier
                .size(26.dp)
                .clip(CircleShape)
                .background(if (isToday) MaterialTheme.colorScheme.primary else bgColor),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = day.dayOfMonth.toString(),
                style = MaterialTheme.typography.bodySmall,
                fontWeight = if (isToday || isSelected) FontWeight.Bold else FontWeight.Medium,
                color = when {
                    isToday -> MaterialTheme.colorScheme.onPrimary
                    !inCurrentMonth -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f)
                    else -> MaterialTheme.colorScheme.onSurface
                },
            )
        }

        if (items.isNotEmpty()) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(3.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                items.take(3).forEach { item ->
                    val dotColor = if (item.kind == WorkspaceCalendarItemKind.DUE && item.isOverdue(today, zoneId)) {
                        MaterialTheme.colorScheme.error
                    } else if (item.kind == WorkspaceCalendarItemKind.DUE) {
                        SpitiColors.WarningLight
                    } else {
                        MaterialTheme.colorScheme.primary
                    }
                    Box(
                        modifier = Modifier
                            .size(5.dp)
                            .clip(CircleShape)
                            .background(dotColor),
                    )
                }
            }
        } else {
            Spacer(modifier = Modifier.height(5.dp))
        }
    }
}

@Composable
private fun ExpandedMonthDayCell(
    day: LocalDate,
    isSelected: Boolean,
    isToday: Boolean,
    inCurrentMonth: Boolean,
    inDragHighlight: Boolean,
    items: List<WorkspaceCalendarItem>,
    nonMatchingItemIds: Set<String>,
    today: LocalDate,
    zoneId: ZoneId,
    onPositioned: (LayoutCoordinates) -> Unit,
    onClick: () -> Unit,
    onOpenPage: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val bgColor = when {
        inDragHighlight -> MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.85f)
        isSelected -> MaterialTheme.colorScheme.surfaceContainerHigh
        inCurrentMonth -> MaterialTheme.colorScheme.surface
        else -> MaterialTheme.colorScheme.surfaceContainerLow
    }

    Column(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bgColor)
            .border(
                width = if (isToday || isSelected) 1.5.dp else 0.75.dp,
                color = if (isToday) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant,
                shape = RoundedCornerShape(8.dp),
            )
            .onGloballyPositioned(onPositioned)
            .clickable(onClick = onClick)
            .padding(4.dp)
            .testTag("calendar-day-cell-$day"),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .size(22.dp)
                    .clip(CircleShape)
                    .background(if (isToday) MaterialTheme.colorScheme.primary else bgColor),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = day.dayOfMonth.toString(),
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = if (isToday || isSelected) FontWeight.Bold else FontWeight.Medium,
                    color = when {
                        isToday -> MaterialTheme.colorScheme.onPrimary
                        !inCurrentMonth -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f)
                        else -> MaterialTheme.colorScheme.onSurface
                    },
                )
            }
        }

        items.take(3).forEach { item ->
            val isNonMatching = item.id in nonMatchingItemIds
            val pillContainer = when {
                item.kind == WorkspaceCalendarItemKind.DUE && item.isOverdue(today, zoneId) ->
                    MaterialTheme.colorScheme.errorContainer
                item.kind == WorkspaceCalendarItemKind.DUE ->
                    MaterialTheme.colorScheme.secondaryContainer
                else -> MaterialTheme.colorScheme.primaryContainer
            }
            val pillContent = when {
                item.kind == WorkspaceCalendarItemKind.DUE && item.isOverdue(today, zoneId) ->
                    MaterialTheme.colorScheme.onErrorContainer
                else -> MaterialTheme.colorScheme.onPrimaryContainer
            }
            Surface(
                color = pillContainer,
                shape = RoundedCornerShape(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .alpha(if (isNonMatching) ViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f)
                    .clickable { onOpenPage(item.pagePath) },
            ) {
                val time = item.shortTimeLabel(day, zoneId)
                Text(
                    text = if (time != null) "$time ${item.title}" else item.title,
                    style = MaterialTheme.typography.labelSmall,
                    color = pillContent,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }
        }
        if (items.size > 3) {
            Text(
                text = "+${items.size - 3} more",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
    }
}

@Composable
private fun AgendaCalendarPane(
    items: List<WorkspaceCalendarItem>,
    nonMatchingItemIds: Set<String>,
    hasFilters: Boolean,
    today: LocalDate,
    zoneId: ZoneId,
    onOpenPage: (String) -> Unit,
) {
    val sections: List<CalendarAgendaSection> = remember(items, zoneId) {
        WorkspaceCalendarSnapshot.agendaSections(items, zoneId)
    }

    if (sections.isEmpty()) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(32.dp),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(
                    imageVector = Icons.Default.CalendarMonth,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(40.dp),
                )
                Text(
                    text = if (hasFilters) "No matching events" else "No upcoming events or due dates",
                    style = MaterialTheme.typography.titleMedium,
                    textAlign = TextAlign.Center,
                )
            }
        }
        return
    }

    val headerFmt = remember { DateTimeFormatter.ofPattern("EEEE, MMM d, yyyy", Locale.getDefault()) }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .testTag("calendar-agenda-list"),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        sections.forEach { section ->
            item(key = "agenda-header-${section.day}") {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = section.day.format(headerFmt),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        color = if (section.day == today) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                    )
                    if (section.day == today) {
                        Surface(
                            color = MaterialTheme.colorScheme.primaryContainer,
                            shape = RoundedCornerShape(999.dp),
                        ) {
                            Text(
                                text = "Today",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onPrimaryContainer,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                            )
                        }
                    }
                }
            }
            items(
                items = section.items,
                key = { "agenda-${section.day}-${it.id}" },
            ) { item ->
                CalendarItemCard(
                    item = item,
                    day = section.day,
                    today = today,
                    isNonMatching = item.id in nonMatchingItemIds,
                    zoneId = zoneId,
                    onClick = { onOpenPage(item.pagePath) },
                )
            }
        }
    }
}

@Composable
private fun DayInspectorPanel(
    day: LocalDate,
    today: LocalDate,
    items: List<WorkspaceCalendarItem>,
    nonMatchingItemIds: Set<String>,
    zoneId: ZoneId,
    onClose: () -> Unit,
    onOpenPage: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val fmt = remember { DateTimeFormatter.ofPattern("EEE, MMM d", Locale.getDefault()) }
    Column(
        modifier = modifier
            .background(MaterialTheme.colorScheme.surfaceContainerLow)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = if (day == today) "Today · ${day.format(fmt)}" else day.format(fmt),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            IconButton(onClick = onClose) {
                Icon(Icons.Default.Close, contentDescription = "Close inspector")
            }
        }

        if (items.isEmpty()) {
            Text(
                text = "Nothing scheduled on ${day.format(fmt)}.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        } else {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(items = items, key = { "inspector-${it.id}" }) { item ->
                    CalendarItemCard(
                        item = item,
                        day = day,
                        today = today,
                        isNonMatching = item.id in nonMatchingItemIds,
                        zoneId = zoneId,
                        onClick = { onOpenPage(item.pagePath) },
                    )
                }
            }
        }
    }
}

@Composable
private fun CalendarItemCard(
    item: WorkspaceCalendarItem,
    day: LocalDate,
    today: LocalDate,
    isNonMatching: Boolean,
    zoneId: ZoneId,
    onClick: () -> Unit,
) {
    val isOverdue = item.isOverdue(today, zoneId)
    val accent = when {
        isOverdue -> MaterialTheme.colorScheme.error
        item.kind == WorkspaceCalendarItemKind.DUE -> SpitiColors.WarningLight
        else -> MaterialTheme.colorScheme.primary
    }

    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (isNonMatching) ViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                modifier = Modifier
                    .width(4.dp)
                    .height(34.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(accent),
            )
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = if (item.icon != null) "${item.icon} ${item.title}" else item.title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "${item.timeSubtitle(day, today, zoneId)} · ${item.sourceLabel}",
                    style = MaterialTheme.typography.bodySmall,
                    color = if (isOverdue) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Icon(
                imageVector = Icons.Default.ChevronRight,
                contentDescription = "Open note",
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

