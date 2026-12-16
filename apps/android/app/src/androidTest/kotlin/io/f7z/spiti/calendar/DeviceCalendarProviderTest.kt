package io.f7z.spiti.calendar

import android.content.ContentResolver
import android.content.pm.PackageManager
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.views.CalendarMirrorEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.time.Instant
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class DeviceCalendarProviderTest {
    @Test
    fun reconcilesDeviceCalendarRowsAndRemovesTheMirror() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        for (permission in DeviceCalendarMirror.REQUIRED_PERMISSIONS) {
            if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
                instrumentation.uiAutomation.grantRuntimePermission(context.packageName, permission)
            }
            assertEquals(permission, PackageManager.PERMISSION_GRANTED, context.checkSelfPermission(permission))
        }
        val resolver = context.contentResolver
        checkNotNull(resolver.acquireUnstableContentProviderClient(Calendars.CONTENT_URI)) {
            "This emulator image needs an enabled Calendar Provider (authority ${CalendarContract.AUTHORITY})."
        }.close()
        val provider = DeviceCalendarProvider(context)
        val group = UUID.randomUUID().toString()
        val key = CalendarMirrorKey(group, "fixture-calendar")
        val title = "Spiti+ Calendar Provider fixture $group"
        val account = "${context.packageName}.calendar-mirrors"
        val allDay = CalendarMirrorEvent(
            key = "$group-all-day",
            title = "Fixture trip",
            description = "Synthetic range",
            startMs = Instant.parse("2026-03-07T00:00:00Z").toEpochMilli(),
            endMs = Instant.parse("2026-03-10T00:00:00Z").toEpochMilli(),
            allDay = true,
            timeZone = "UTC",
        )
        val timed = CalendarMirrorEvent(
            key = "$group-timed",
            title = "Fixture breakfast",
            description = "Synthetic appointment",
            startMs = Instant.parse("2026-03-08T13:00:00Z").toEpochMilli(),
            endMs = Instant.parse("2026-03-08T14:30:00Z").toEpochMilli(),
            allDay = false,
            timeZone = "America/New_York",
        )
        val updated = timed.copy(
            title = "Fixture coffee",
            description = "Synthetic appointment moved",
            startMs = Instant.parse("2026-03-08T14:00:00Z").toEpochMilli(),
            endMs = Instant.parse("2026-03-08T14:45:00Z").toEpochMilli(),
        )

        try {
            provider.reconcile(key, title, listOf(allDay, timed))
            val calendar = resolver.calendarIds(account, title).single()
            val original = resolver.eventRows(calendar)
            assertEquals(2, original.size)
            assertEquals(setOf(allDay, timed), original.map { it.event }.toSet())

            provider.reconcile(key, title, listOf(allDay, timed))
            assertEquals(listOf(calendar), resolver.calendarIds(account, title))
            assertEquals(original, resolver.eventRows(calendar))

            provider.reconcile(key, title, listOf(updated))
            val timedRowId = original.single { it.event == timed }.id
            assertEquals(listOf(EventRow(timedRowId, updated)), resolver.eventRows(calendar))

            provider.remove(key)
            assertTrue("The synthetic calendar should be removed", resolver.calendarIds(account, title).isEmpty())
            assertTrue("The synthetic calendar should have no remaining events", resolver.eventRows(calendar).isEmpty())
        } finally {
            provider.remove(key)
        }
    }

    private fun ContentResolver.calendarIds(account: String, title: String): List<Long> =
        checkNotNull(query(
            Calendars.CONTENT_URI,
            arrayOf(Calendars._ID),
            "${Calendars.ACCOUNT_NAME} = ? AND ${Calendars.ACCOUNT_TYPE} = ? AND ${Calendars.CALENDAR_DISPLAY_NAME} = ?",
            arrayOf(account, CalendarContract.ACCOUNT_TYPE_LOCAL, title),
            null,
        )).use { cursor ->
            buildList {
                while (cursor.moveToNext()) add(cursor.getLong(0))
            }
        }

    private fun ContentResolver.eventRows(calendar: Long): List<EventRow> = checkNotNull(query(
        Events.CONTENT_URI,
        arrayOf(
            Events._ID, Events.SYNC_DATA1, Events.TITLE, Events.DESCRIPTION,
            Events.DTSTART, Events.DTEND, Events.ALL_DAY, Events.EVENT_TIMEZONE,
        ),
        "${Events.CALENDAR_ID} = ?",
        arrayOf(calendar.toString()),
        Events._ID,
    )).use { cursor ->
        buildList {
            while (cursor.moveToNext()) {
                val marker = cursor.getString(1).orEmpty()
                assertTrue("The event should have a mirror ownership marker", marker.startsWith("spiti-mirror:"))
                add(EventRow(
                    id = cursor.getLong(0),
                    event = CalendarMirrorEvent(
                        key = marker.removePrefix("spiti-mirror:"),
                        title = cursor.getString(2),
                        description = cursor.getString(3),
                        startMs = cursor.getLong(4),
                        endMs = cursor.getLong(5),
                        allDay = cursor.getInt(6) == 1,
                        timeZone = cursor.getString(7),
                    ),
                ))
            }
        }
    }

    private data class EventRow(val id: Long, val event: CalendarMirrorEvent)
}
