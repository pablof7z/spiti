package io.f7z.spiti.calendar

import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import io.f7z.spiti.domain.views.CalendarMirrorEvent
import java.security.MessageDigest
import java.time.ZoneId

internal class DeviceCalendarProvider(context: Context) {
    private val resolver = context.contentResolver
    private val account = "${context.packageName}.calendar-mirrors"
    private val calendars = Calendars.CONTENT_URI.asLocalAdapter()
    private val events = Events.CONTENT_URI.asLocalAdapter()

    fun reconcile(key: CalendarMirrorKey, title: String, desired: List<CalendarMirrorEvent>) {
        val existing = ownedCalendar(key)
        val calendarId = if (existing == null) {
            val result = checkNotNull(resolver.insert(calendars, ContentValues().apply {
                put(Calendars.ACCOUNT_NAME, account)
                put(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
                put(Calendars.NAME, key.calendarName)
                put(Calendars.CALENDAR_DISPLAY_NAME, title)
                put(Calendars.OWNER_ACCOUNT, account)
                put(Calendars.CALENDAR_ACCESS_LEVEL, Calendars.CAL_ACCESS_OWNER)
                put(Calendars.CALENDAR_COLOR, 0xFFA8491D.toInt())
                put(Calendars.CALENDAR_TIME_ZONE, ZoneId.systemDefault().id)
                put(Calendars.VISIBLE, 1)
                put(Calendars.SYNC_EVENTS, 1)
            }))
            ContentUris.parseId(result)
        } else {
            if (existing.title != title) {
                resolver.update(ContentUris.withAppendedId(calendars, existing.id), ContentValues().apply {
                    put(Calendars.CALENDAR_DISPLAY_NAME, title)
                }, null, null)
            }
            existing.id
        }

        val rowsByKey = readEvents(calendarId).filter { it.key != null }.groupBy { it.key }
        val desiredByKey = desired.associateBy(CalendarMirrorEvent::key)
        val operations = mutableListOf<ContentProviderOperation>()
        for ((key, rows) in rowsByKey) {
            val keep = if (key in desiredByKey) rows.first().id else null
            for (row in rows) {
                if (row.id != keep) {
                    operations += ContentProviderOperation.newDelete(eventUri(row.id)).build()
                }
            }
        }
        for (event in desiredByKey.values) {
            val row = rowsByKey[event.key]?.firstOrNull()
            if (row == null) {
                operations += ContentProviderOperation.newInsert(events)
                    .withValues(event.values(calendarId)).build()
            } else if (row.event != event) {
                operations += ContentProviderOperation.newUpdate(eventUri(row.id))
                    .withValues(event.values(calendarId)).build()
            }
        }
        apply(operations)
    }

    fun remove(key: CalendarMirrorKey) {
        val calendar = ownedCalendar(key) ?: return
        val rows = readEvents(calendar.id)
        if (rows.any { it.key == null }) {
            // Retain manually added events in a local calendar that has been used for more than mirroring.
            apply(rows.filter { it.key != null }.map { ContentProviderOperation.newDelete(eventUri(it.id)).build() })
        } else {
            resolver.delete(ContentUris.withAppendedId(calendars, calendar.id), null, null)
        }
    }

    private fun apply(operations: List<ContentProviderOperation>) {
        for (batch in operations.chunked(100)) {
            resolver.applyBatch(CalendarContract.AUTHORITY, ArrayList(batch))
        }
    }

    private fun ownedCalendar(key: CalendarMirrorKey): CalendarRow? {
        return checkNotNull(resolver.query(
            calendars,
            arrayOf(Calendars._ID, Calendars.CALENDAR_DISPLAY_NAME),
            "${Calendars.ACCOUNT_NAME} = ? AND ${Calendars.ACCOUNT_TYPE} = ? AND ${Calendars.NAME} = ?",
            arrayOf(account, CalendarContract.ACCOUNT_TYPE_LOCAL, key.calendarName),
            null,
        )).use { cursor ->
            if (cursor.moveToFirst()) CalendarRow(cursor.getLong(0), cursor.getString(1)) else null
        }
    }

    private fun readEvents(calendarId: Long): List<EventRow> {
        return checkNotNull(resolver.query(
            events,
            arrayOf(
                Events._ID, Events.SYNC_DATA1, Events.TITLE, Events.DESCRIPTION,
                Events.DTSTART, Events.DTEND, Events.ALL_DAY, Events.EVENT_TIMEZONE,
            ),
            "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 0",
            arrayOf(calendarId.toString()),
            Events._ID,
        )).use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val marker = cursor.getString(1).orEmpty()
                    val key = marker.takeIf { it.startsWith(EVENT_PREFIX) }?.removePrefix(EVENT_PREFIX)
                    val event = key?.let {
                        CalendarMirrorEvent(
                            key = it,
                            title = cursor.getString(2).orEmpty(),
                            description = cursor.getString(3).orEmpty(),
                            startMs = cursor.getLong(4),
                            endMs = cursor.getLong(5),
                            allDay = cursor.getInt(6) == 1,
                            timeZone = cursor.getString(7).orEmpty(),
                        )
                    }
                    add(EventRow(cursor.getLong(0), key, event))
                }
            }
        }
    }

    private fun CalendarMirrorEvent.values(calendarId: Long) = ContentValues().apply {
        put(Events.CALENDAR_ID, calendarId)
        put(Events.SYNC_DATA1, EVENT_PREFIX + key)
        put(Events.TITLE, title)
        put(Events.DESCRIPTION, description)
        put(Events.DTSTART, startMs)
        put(Events.DTEND, endMs)
        put(Events.ALL_DAY, if (allDay) 1 else 0)
        put(Events.EVENT_TIMEZONE, timeZone)
    }

    private fun eventUri(id: Long): Uri = ContentUris.withAppendedId(events, id)

    private fun Uri.asLocalAdapter() = buildUpon()
        .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
        .appendQueryParameter(Calendars.ACCOUNT_NAME, account)
        .appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
        .build()

    private val CalendarMirrorKey.calendarName: String
        get() = MessageDigest.getInstance("SHA-256").digest(encoded.toByteArray())
            .joinToString("") { "%02x".format(it) }

    private data class CalendarRow(val id: Long, val title: String?)
    private data class EventRow(val id: Long, val key: String?, val event: CalendarMirrorEvent?)

    private companion object {
        const val EVENT_PREFIX = "spiti-mirror:"
    }
}
