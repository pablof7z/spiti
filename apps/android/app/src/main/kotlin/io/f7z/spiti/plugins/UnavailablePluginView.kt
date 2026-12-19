package io.f7z.spiti.plugins

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ExtensionOff
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import uniffi.notes_peer.FfiUnavailableReason

/**
 * Graceful Material 3 fallback shown when a synced mount belongs to a plugin that is
 * either disabled in the active group or not compiled into this Android build.
 * Designed for high contrast on both Pixel and Daylight DC-1 monochrome Live Paper.
 */
@Composable
fun UnavailablePluginView(
    pluginId: String,
    displayName: String,
    logicalPath: String,
    reason: FfiUnavailableReason,
    onEnableInGroup: (() -> Unit)? = null,
    onOpenSettings: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val isDisabled = reason == FfiUnavailableReason.DISABLED_IN_GROUP
    val title = if (isDisabled) {
        "$displayName is disabled in this group"
    } else {
        "$displayName is unavailable on this device"
    }
    val description = if (isDisabled) {
        "Path $logicalPath is mounted by $displayName, which is currently turned off for this group. No note was created."
    } else {
        "Path $logicalPath is mounted by plugin \"$pluginId\", which is not compiled into this Spiti+ build. Synced mount settings are preserved and no note was created."
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .padding(24.dp)
            .testTag("unavailable-plugin-view"),
        contentAlignment = Alignment.Center,
    ) {
        Card(
            modifier = Modifier.widthIn(max = 480.dp).fillMaxWidth(),
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            Column(
                modifier = Modifier.padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(
                    imageVector = Icons.Default.ExtensionOff,
                    contentDescription = null,
                    modifier = Modifier.size(40.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center,
                )
                Text(
                    text = description,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
                Spacer(modifier = Modifier.height(4.dp))
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (isDisabled && onEnableInGroup != null) {
                        Button(
                            onClick = onEnableInGroup,
                            modifier = Modifier.testTag("unavailable-plugin-enable-button"),
                        ) {
                            Text("Enable $displayName")
                        }
                    }
                    if (onOpenSettings != null) {
                        OutlinedButton(
                            onClick = onOpenSettings,
                            modifier = Modifier.testTag("unavailable-plugin-settings-button"),
                        ) {
                            Icon(
                                imageVector = Icons.Default.Settings,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Text("Settings", modifier = Modifier.padding(start = 6.dp))
                        }
                    }
                }
            }
        }
    }
}
