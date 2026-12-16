package io.f7z.spiti.ui.views

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.f7z.spiti.calendar.CalendarMirrorKey
import io.f7z.spiti.calendar.CalendarMirrorMode
import io.f7z.spiti.calendar.DeviceCalendarMirror
import kotlinx.coroutines.launch

@Composable
internal fun CalendarMirrorSettings(
    mirror: DeviceCalendarMirror,
    key: CalendarMirrorKey,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val statuses by mirror.statuses.collectAsState()
    val status = statuses[key]
    var denied by remember(key) { mutableStateOf(false) }
    var removing by remember(key) { mutableStateOf(false) }
    var busy by remember(key) { mutableStateOf(false) }

    fun applyChange() {
        busy = true
        scope.launch {
            try {
                if (removing || status?.mode == CalendarMirrorMode.REMOVE_PENDING) mirror.remove(key)
                else mirror.enable(key)
            } finally {
                busy = false
                removing = false
            }
        }
    }

    val requestPermissions = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) {
        denied = !mirror.hasPermissions()
        if (!denied) applyChange()
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Device calendar") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    when {
                        denied -> "Allow Calendar access in system settings, then try again."
                        removing -> "Remove this mirror and its events from your device calendar?"
                        status?.message != null -> status.message
                        status?.mode == CalendarMirrorMode.ENABLED ->
                            "This saved view updates a separate calendar on this device. Edit the source notes in Spiti+."
                        status?.mode == CalendarMirrorMode.PAUSED ->
                            "Updates are paused. The last events are still in your calendar."
                        else -> "Show events from this saved view in a separate calendar stored on this device."
                    },
                )
                if (denied) {
                    TextButton(onClick = {
                        context.startActivity(Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", context.packageName, null),
                        ))
                    }) { Text("Open app settings") }
                }
                if (!removing && status?.mode == CalendarMirrorMode.ENABLED) {
                    TextButton(
                        enabled = !busy,
                        onClick = { scope.launch { mirror.pause(key) } },
                    ) { Text("Pause updates") }
                }
                if (!removing && status != null && status.mode != CalendarMirrorMode.REMOVE_PENDING) {
                    TextButton(enabled = !busy, onClick = { removing = true }) { Text("Remove calendar…") }
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !busy && (removing || status?.mode != CalendarMirrorMode.ENABLED || status?.message != null),
                onClick = {
                    denied = false
                    if (mirror.hasPermissions()) applyChange()
                    else if (removing) {
                        // Disable projection immediately even when permission to remove existing rows was lost.
                        applyChange()
                    } else {
                        requestPermissions.launch(DeviceCalendarMirror.REQUIRED_PERMISSIONS)
                    }
                },
                modifier = Modifier.testTag("device-calendar-confirm"),
            ) {
                Text(when {
                    removing -> "Remove calendar"
                    status?.mode == CalendarMirrorMode.REMOVE_PENDING || status?.message != null -> "Try again"
                    status?.mode == CalendarMirrorMode.PAUSED -> "Resume updates"
                    status?.mode == CalendarMirrorMode.ENABLED -> "Enabled"
                    else -> "Show in calendar"
                })
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Close") } },
    )
}
