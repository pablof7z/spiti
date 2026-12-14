package io.f7z.spiti.ui.settings

import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AddLink
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.LaptopMac
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material.icons.filled.TabletAndroid
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.state.LinkedDeviceSummary
import io.f7z.spiti.state.PairingHostSession
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.onboarding.QrCodeImage
import io.f7z.spiti.ui.onboarding.QrScannerDialog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesSettingsScreen(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    onBack: () -> Unit,
) {
    var showAddDeviceHost by remember { mutableStateOf(false) }
    var showLinkExistingDialog by remember { mutableStateOf(false) }
    var showLinkScanner by remember { mutableStateOf(false) }
    var deviceToRemove by remember { mutableStateOf<LinkedDeviceSummary?>(null) }

    val canHostPairing = state.activeGroupId != null && state.syncStatus != SyncStatus.APPROVAL_REQUIRED

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Devices") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item(key = "device-actions") {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilledTonalButton(
                        enabled = canHostPairing,
                        onClick = { showAddDeviceHost = true },
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("devices-add-button"),
                    ) {
                        Icon(Icons.Default.QrCode2, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.size(8.dp))
                        Text("Add a Device")
                    }
                    OutlinedButton(
                        onClick = { showLinkExistingDialog = true },
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("devices-link-existing-button"),
                    ) {
                        Icon(Icons.Default.AddLink, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.size(8.dp))
                        Text("Link to Existing Device")
                    }
                }
            }

            item(key = "devices-section-header") {
                Text(
                    text = "Linked Devices",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 6.dp),
                )
            }

            if (state.linkedDevices.isEmpty()) {
                item(key = "devices-empty") {
                    Text(
                        text = "No linked devices listed yet.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            } else {
                items(items = state.linkedDevices, key = { it.id }) { device ->
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("device-row-${device.id}"),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Icon(
                                imageVector = deviceIcon(device.deviceClass),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = device.displayName,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                val subtitle = if (device.isCurrentDevice) {
                                    "This device \u00b7 ${device.groupCountLabel}"
                                } else {
                                    device.groupCountLabel
                                }
                                Text(
                                    text = subtitle,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            if (!device.isCurrentDevice) {
                                IconButton(
                                    onClick = { deviceToRemove = device },
                                    modifier = Modifier.testTag("device-remove-${device.id}"),
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Delete,
                                        contentDescription = "Remove ${device.displayName}",
                                        tint = MaterialTheme.colorScheme.error,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showAddDeviceHost) {
        PairingHostDialog(
            store = store,
            onDismiss = { showAddDeviceHost = false },
        )
    }

    if (showLinkExistingDialog) {
        var pairingLink by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showLinkExistingDialog = false },
            title = { Text("Link to Existing Device") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        text = "Open Settings -> Devices -> Add a Device on your other device, then scan or paste its pairing link.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    FilledTonalButton(
                        onClick = {
                            showLinkExistingDialog = false
                            showLinkScanner = true
                        },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.size(8.dp))
                        Text("Scan Pairing QR")
                    }
                    OutlinedTextField(
                        value = pairingLink,
                        onValueChange = { pairingLink = it },
                        label = { Text("Pairing link") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            },
            confirmButton = {
                TextButton(
                    enabled = pairingLink.isNotBlank(),
                    onClick = {
                        showLinkExistingDialog = false
                        store.joinOrPairByInput(pairingLink)
                    },
                ) {
                    Text("Link")
                }
            },
            dismissButton = {
                TextButton(onClick = { showLinkExistingDialog = false }) {
                    Text("Cancel")
                }
            },
        )
    }

    if (showLinkScanner) {
        QrScannerDialog(
            title = "Scan Pairing QR",
            onDismiss = { showLinkScanner = false },
            onScannedValidLink = { scanned ->
                store.joinOrPairByInput(scanned)
                true
            },
        )
    }

    val target = deviceToRemove
    if (target != null) {
        AlertDialog(
            onDismissRequest = { deviceToRemove = null },
            title = { Text("Remove \"${target.displayName}\"?") },
            text = {
                Text("This device will lose access across ${target.groupCountLabel} and stop syncing.")
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        deviceToRemove = null
                        store.removeLinkedDevice(target)
                    },
                ) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { deviceToRemove = null }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun PairingHostDialog(
    store: WorkspaceStore,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current

    var session by remember { mutableStateOf<PairingHostSession?>(null) }
    var pairedDeviceName by remember { mutableStateOf<String?>(null) }
    var hostError by remember { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        val started = store.startPairingHost()
        started.onSuccess { activeSession ->
            session = activeSession
            try {
                val deviceName = withContext(Dispatchers.IO) {
                    activeSession.host.waitForPairing()
                }
                pairedDeviceName = deviceName
                store.refreshAfterPairingHost()
            } catch (_: CancellationException) {
                // Dialog dismissed cleanly
            } catch (t: Throwable) {
                hostError = t.message ?: "Pairing was cancelled or timed out."
            }
        }.onFailure { err ->
            hostError = err.message ?: "Couldn't start device pairing."
        }
    }

    DisposableEffect(session) {
        val currentSession = session
        onDispose {
            if (currentSession != null) {
                runCatching { currentSession.host.cancel() }
                runCatching { currentSession.host.close() }
            }
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Add a Device") },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                val doneName = pairedDeviceName
                val currentSession = session
                when {
                    doneName != null -> {
                        Icon(
                            imageVector = Icons.Default.CheckCircle,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(44.dp),
                        )
                        Text(
                            text = "Linked \"$doneName\"",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "Your new device now has access to your joined groups.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    hostError != null -> {
                        Text(
                            text = hostError!!,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                    currentSession == null -> {
                        CircularProgressIndicator()
                        Text("Preparing pairing code\u2026", style = MaterialTheme.typography.bodySmall)
                    }
                    else -> {
                        Box(
                            modifier = Modifier.fillMaxWidth(),
                            contentAlignment = Alignment.Center,
                        ) {
                            QrCodeImage(
                                content = currentSession.pairingUrl,
                                contentDescription = "Device pairing QR code",
                                size = 200.dp,
                                modifier = Modifier.testTag("pairing-qr-image"),
                            )
                        }
                        Text(
                            text = currentSession.pairingUrl,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedButton(
                                onClick = {
                                    clipboard.setText(AnnotatedString(currentSession.pairingUrl))
                                    copied = true
                                },
                                modifier = Modifier.weight(1f),
                            ) {
                                Icon(
                                    if (copied) Icons.Default.Check else Icons.Default.ContentCopy,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp),
                                )
                                Spacer(Modifier.size(4.dp))
                                Text(if (copied) "Copied" else "Copy")
                            }
                            FilledTonalButton(
                                onClick = {
                                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                        type = "text/plain"
                                        putExtra(Intent.EXTRA_TEXT, currentSession.pairingUrl)
                                    }
                                    context.startActivity(Intent.createChooser(sendIntent, "Share pairing link"))
                                },
                                modifier = Modifier.weight(1f),
                            ) {
                                Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.size(4.dp))
                                Text("Share")
                            }
                        }
                        Surface(
                            color = MaterialTheme.colorScheme.surfaceContainer,
                            shape = MaterialTheme.shapes.small,
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                                Text(
                                    text = "Waiting for your other device\u2026",
                                    style = MaterialTheme.typography.bodySmall,
                                )
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(if (pairedDeviceName != null) "Done" else "Close")
            }
        },
    )
}

private fun deviceIcon(deviceClass: String?): ImageVector = when (deviceClass?.lowercase()) {
    "mac" -> Icons.Default.LaptopMac
    "ipad", "android-tablet" -> Icons.Default.TabletAndroid
    "iphone", "android" -> Icons.Default.Smartphone
    else -> Icons.Default.Devices
}
