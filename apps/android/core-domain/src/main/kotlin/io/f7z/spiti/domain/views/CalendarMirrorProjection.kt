package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit

data class CalendarMirrorEvent(
    val key: String,
    val title: String,
    val description: String,
    val startMs: Long,
    val endMs: Long,
    val allDay: Boolean,
    val timeZone: String,
)

fun WorkspaceCalendarItem.toCalendarMirrorEvent(
    workspaceName: String,
    zone: ZoneId = ZoneId.systemDefault(),
): CalendarMirrorEvent {
    val start = Instant.ofEpochMilli(startEpochMs)
    val end = Instant.ofEpochMilli(endEpochMs)
    // Calendar Provider expects an exclusive end and UTC midnights for all-day events.
    val startMs = if (isAllDay) {
        start.atZone(zone).toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    } else {
        startEpochMs
    }
    val endMs = if (isAllDay) {
        end.atZone(zone).toLocalDate().plusDays(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    } else {
        if (endEpochMs > startEpochMs) endEpochMs else start.plus(1, ChronoUnit.MINUTES).toEpochMilli()
    }
    return CalendarMirrorEvent(
        key = id,
        title = if (kind == WorkspaceCalendarItemKind.DUE && !title.startsWith("due", ignoreCase = true)) {
            "Due: $title"
        } else {
            title
        },
        description = listOfNotNull(
            "Synced from Spiti+. Edit in Spiti+.",
            NotesInviteLinkParser.buildNoteUrl(workspaceName, pagePath, id),
        ).joinToString("\n\n"),
        startMs = startMs,
        endMs = endMs,
        allDay = isAllDay,
        timeZone = if (isAllDay) "UTC" else zone.id,
    )
}
