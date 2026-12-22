package io.f7z.spiti.ui.settings

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.Extension
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.GroupAdd
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.pluginkit.PluginAppSettingsEntry
import io.f7z.spiti.pluginkit.SpitiLocalStore
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.commands.WorkspaceHotkeySettings
import io.f7z.spiti.ui.commands.WorkspaceHotkeys
import io.f7z.spiti.ui.onboarding.CreateGroupScreen
import io.f7z.spiti.ui.onboarding.JoinGroupScreen
import io.f7z.spiti.ui.onboarding.QrCodeImage
import io.f7z.spiti.ui.shell.ProfileAvatar
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

private enum class SettingsRoute {
    ROOT,
    PROFILE,
    APPEARANCE,
    GROUPS,
    GROUP_DETAIL,
    GROUP_MEMBERS,
    GROUP_PROPERTIES,
    DEVICES,
    NOSTR,
    PLUGIN_DETAIL,
    CREATE_GROUP,
    JOIN_GROUP,
}

@Composable
fun SettingsScreen(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    hotkeys: WorkspaceHotkeys,
    onClose: () -> Unit,
) {
    var route by rememberSaveable { mutableStateOf(SettingsRoute.ROOT) }
    var selectedPluginId by rememberSaveable { mutableStateOf<String?>(null) }

    val navigateBack: () -> Unit = {
        route = when (route) {
            SettingsRoute.ROOT -> {
                onClose()
                SettingsRoute.ROOT
            }
            SettingsRoute.PROFILE, SettingsRoute.APPEARANCE, SettingsRoute.GROUPS, SettingsRoute.DEVICES, SettingsRoute.NOSTR, SettingsRoute.PLUGIN_DETAIL -> SettingsRoute.ROOT
            SettingsRoute.GROUP_DETAIL, SettingsRoute.CREATE_GROUP, SettingsRoute.JOIN_GROUP -> SettingsRoute.GROUPS
            SettingsRoute.GROUP_MEMBERS, SettingsRoute.GROUP_PROPERTIES -> SettingsRoute.GROUP_DETAIL
        }
    }

    BackHandler {
        navigateBack()
    }

    when (route) {
        SettingsRoute.ROOT -> SettingsRootPage(
            store = store,
            state = state,
            hotkeys = hotkeys,
            onClose = onClose,
            onOpenProfile = { route = SettingsRoute.PROFILE },
            onOpenAppearance = { route = SettingsRoute.APPEARANCE },
            onOpenGroups = { route = SettingsRoute.GROUPS },
            onOpenDevices = {
                store.refreshLinkedDevices()
                route = SettingsRoute.DEVICES
            },
            onOpenNostr = { route = SettingsRoute.NOSTR },
            onOpenPlugin = { pluginId ->
                selectedPluginId = pluginId
                route = SettingsRoute.PLUGIN_DETAIL
            },
        )
        SettingsRoute.PROFILE -> ProfileEditorPage(
            state = state,
            store = store,
            onBack = navigateBack,
        )
        SettingsRoute.APPEARANCE -> AppearanceSettingsScreen(
            groupKey = state.activeGroupId,
            groupTitle = state.resolvedGroupTitle,
            localSettings = state.localSettings,
            sharedPathSettings = state.sharedPathSettings,
            sidebarNodes = state.sidebarTree,
            canEditShared = state.canMutateGroupSettings,
            onUpdateLocalSettings = { store.updateLocalSettings(it) },
            onUpdateSharedPathSettings = { scopePath, node ->
                store.updateSharedPathSettings(scopePath, node)
            },
            onBack = navigateBack,
        )
        SettingsRoute.GROUPS -> GroupsManagementPage(
            state = state,
            store = store,
            onBack = navigateBack,
            onOpenActiveGroupDetail = { route = SettingsRoute.GROUP_DETAIL },
            onOpenCreateGroup = { route = SettingsRoute.CREATE_GROUP },
            onOpenJoinGroup = { route = SettingsRoute.JOIN_GROUP },
        )
        SettingsRoute.GROUP_DETAIL -> GroupDetailPage(
            state = state,
            store = store,
            onBack = navigateBack,
            onOpenMembers = { route = SettingsRoute.GROUP_MEMBERS },
            onOpenProperties = { route = SettingsRoute.GROUP_PROPERTIES },
            onLeftGroup = { route = SettingsRoute.GROUPS },
        )
        SettingsRoute.GROUP_MEMBERS -> GroupMembersPage(
            state = state,
            store = store,
            onBack = navigateBack,
        )
        SettingsRoute.GROUP_PROPERTIES -> GroupPropertiesPage(
            state = state,
            store = store,
            onBack = navigateBack,
        )
        SettingsRoute.DEVICES -> DevicesSettingsScreen(
            store = store,
            state = state,
            onBack = navigateBack,
        )
        SettingsRoute.NOSTR -> NostrSettingsPage(
            localStore = store.localStore,
            onBack = navigateBack,
        )
        SettingsRoute.PLUGIN_DETAIL -> {
            val entries = store.pluginHost.appSettingsEntries()
            val entry = entries.firstOrNull { it.id == selectedPluginId }
            PluginSettingsDetailPage(
                entry = entry,
                onBack = navigateBack,
            )
        }
        SettingsRoute.CREATE_GROUP -> CreateGroupScreen(
            existingProfileName = state.displayName,
            isBusy = state.isBusy,
            onBack = navigateBack,
            onCreate = { groupName, displayName ->
                store.createGroup(groupName, displayName) {
                    route = SettingsRoute.GROUPS
                }
            },
        )
        SettingsRoute.JOIN_GROUP -> JoinGroupScreen(
            isBusy = state.isBusy,
            onBack = navigateBack,
            onJoinInput = { link ->
                store.joinOrPairByInput(link) {
                    route = SettingsRoute.GROUPS
                }
            },
        )
    }

    val error = state.errorMessage
    if (error != null) {
        AlertDialog(
            onDismissRequest = { store.clearError() },
            title = { Text("Spiti+") },
            text = { Text(error) },
            confirmButton = {
                TextButton(onClick = { store.clearError() }) {
                    Text("OK")
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsRootPage(
    store: WorkspaceStore,
    state: WorkspaceUiState,
    hotkeys: WorkspaceHotkeys,
    onClose: () -> Unit,
    onOpenProfile: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenGroups: () -> Unit,
    onOpenDevices: () -> Unit,
    onOpenNostr: () -> Unit,
    onOpenPlugin: (String) -> Unit,
) {
    var showHotkeys by remember { mutableStateOf(false) }
    val pluginHostState by store.pluginHost.state.collectAsState()
    val localStoreRevision by store.localStore.revision.collectAsState()
    val pluginEntries = remember(pluginHostState.compiledPluginIds) {
        store.pluginHost.appSettingsEntries()
    }
    if (showHotkeys) WorkspaceHotkeySettings(hotkeys, onDismiss = { showHotkeys = false })

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Settings") },
                navigationIcon = {
                    IconButton(onClick = onClose, modifier = Modifier.testTag("settings-close-button")) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to notes")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Card(
                onClick = onOpenProfile,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-profile-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    ProfileAvatar(
                        avatarBytes = state.avatarBytes,
                        name = state.resolvedDisplayName,
                        size = 46.dp,
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = state.resolvedDisplayName,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "Profile name and photo",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            ListItem(
                headlineContent = { Text("Keyboard shortcuts") },
                trailingContent = { Icon(Icons.Default.ChevronRight, contentDescription = null) },
                modifier = Modifier.clickable { showHotkeys = true }.testTag("settings-hotkeys-row"),
            )

            Card(
                onClick = onOpenAppearance,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-appearance-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Palette,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    val appAppearance = state.resolvedAppearance(forNotePath = null)
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Appearance",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "${appAppearance.bodyFont.displayName} \u00b7 ${appAppearance.fontSize.displayName}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            Card(
                onClick = onOpenGroups,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-groups-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Group,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Workspaces",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "${state.joinedGroups.size} joined \u00b7 Active: ${state.resolvedGroupTitle}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            Card(
                onClick = onOpenDevices,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-devices-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Devices,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Devices",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = "${state.linkedDevices.size} linked",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            Card(
                onClick = onOpenNostr,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-nostr-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Key,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    val relayConfigured = remember(localStoreRevision) {
                        store.localStore.string(SpitiLocalStore.Keys.NOSTR_RELAY)
                    }
                    val hasKey = remember(localStoreRevision) {
                        store.localStore.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC)
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Nostr",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = when {
                                relayConfigured != null && hasKey -> "Relay & signing key configured"
                                relayConfigured != null -> relayConfigured
                                hasKey -> "Signing key configured"
                                else -> "Shared relay & device-local signing key"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            if (pluginEntries.isNotEmpty()) {
                Text(
                    text = "Plugins (${state.resolvedGroupTitle})",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(top = 8.dp, start = 4.dp),
                )
                for (entry in pluginEntries) {
                    val isEnabled = entry.id in pluginHostState.enabledPluginIds
                    Card(
                        onClick = { onOpenPlugin(entry.id) },
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("settings-plugin-row-${entry.id}"),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(14.dp),
                        ) {
                            Icon(
                                imageVector = entry.icon,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = entry.title,
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Text(
                                    text = if (isEnabled) "Enabled in this workspace" else "Off in this workspace",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Icon(Icons.Default.ChevronRight, contentDescription = null)
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NostrSettingsPage(
    localStore: SpitiLocalStore,
    onBack: () -> Unit,
) {
    var relayInput by rememberSaveable {
        mutableStateOf(localStore.string(SpitiLocalStore.Keys.NOSTR_RELAY).orEmpty())
    }
    var nsecInput by remember { mutableStateOf("") }
    var hasSavedKey by remember { mutableStateOf(localStore.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC)) }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Nostr") },
                navigationIcon = {
                    IconButton(onClick = onBack, modifier = Modifier.testTag("nostr-settings-back")) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                text = "Stored only on this device. Never synced to Loro or group settings.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            OutlinedTextField(
                value = relayInput,
                onValueChange = {
                    relayInput = it
                    errorMessage = null
                    statusMessage = null
                },
                label = { Text("Relay URL (wss://…)") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().testTag("nostr-relay-input"),
            )
            OutlinedTextField(
                value = nsecInput,
                onValueChange = {
                    nsecInput = it
                    errorMessage = null
                    statusMessage = null
                },
                label = { Text(if (hasSavedKey) "Replace signing key (nsec1… or hex)" else "Signing key (nsec1… or hex)") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth().testTag("nostr-nsec-input"),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Button(
                    onClick = {
                        if (!SpitiLocalStore.isValidRelayUrl(relayInput)) {
                            errorMessage = "Invalid relay URL. Expected ws:// or wss://."
                            return@Button
                        }
                        if (nsecInput.isNotBlank() && !SpitiLocalStore.isValidNsec(nsecInput)) {
                            errorMessage = "Invalid signing key. Expected nsec1… or 64-char hex."
                            return@Button
                        }
                        try {
                            localStore.set(relayInput, SpitiLocalStore.Keys.NOSTR_RELAY)
                            if (nsecInput.isNotBlank()) {
                                localStore.setSecret(nsecInput, SpitiLocalStore.Keys.NOSTR_NSEC)
                                hasSavedKey = true
                                nsecInput = ""
                            }
                            errorMessage = null
                            statusMessage = "Saved on this device."
                        } catch (e: Throwable) {
                            errorMessage = e.message ?: "Failed to save Nostr settings"
                        }
                    },
                    modifier = Modifier.testTag("nostr-save-button"),
                ) {
                    Text("Save")
                }
                if (hasSavedKey) {
                    OutlinedButton(
                        onClick = {
                            localStore.setSecret(null, SpitiLocalStore.Keys.NOSTR_NSEC)
                            hasSavedKey = false
                            statusMessage = "Signing key cleared."
                        },
                    ) {
                        Text("Clear Key")
                    }
                }
            }
            errorMessage?.let {
                Text(text = it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
            }
            statusMessage?.let {
                Text(text = it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PluginSettingsDetailPage(
    entry: PluginAppSettingsEntry?,
    onBack: () -> Unit,
) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(entry?.title ?: "Plugin") },
                navigationIcon = {
                    IconButton(onClick = onBack, modifier = Modifier.testTag("plugin-settings-back")) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            if (entry != null) {
                entry.content()
            } else {
                Text(
                    text = "Plugin settings unavailable.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.Center),
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ProfileEditorPage(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var nameInput by rememberSaveable(state.resolvedDisplayName) { mutableStateOf(state.resolvedDisplayName) }
    var pendingAvatar by remember { mutableStateOf(state.avatarBytes) }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    LaunchedEffect(state.avatarBytes) {
        if (pendingAvatar == null && state.avatarBytes != null) {
            pendingAvatar = state.avatarBytes
        }
    }

    val photoPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            scope.launch {
                val processed = withContext(Dispatchers.IO) {
                    WorkspaceStore.processAvatarFromUri(context, uri)
                }
                if (processed != null) {
                    pendingAvatar = processed
                }
            }
        }
    }

    val takePictureLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.TakePicture(),
    ) { success ->
        val uri = pendingCameraUri
        if (success && uri != null) {
            scope.launch {
                val processed = withContext(Dispatchers.IO) {
                    WorkspaceStore.processAvatarFromUri(context, uri)
                }
                if (processed != null) {
                    pendingAvatar = processed
                }
            }
        }
    }

    val launchCameraCapture = {
        val cacheDir = File(context.cacheDir, "camera").apply { mkdirs() }
        val photoFile = File(cacheDir, "avatar-capture.jpg")
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", photoFile)
        pendingCameraUri = uri
        takePictureLauncher.launch(uri)
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            launchCameraCapture()
        }
    }

    val hasCamera = remember(context) {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }

    val trimmedName = nameInput.trim()
    val nameTooLong = trimmedName.toByteArray(Charsets.UTF_8).size > WorkspaceStore.MAX_NAME_UTF8_BYTES
    val canSave = trimmedName.isNotEmpty() && !nameTooLong

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Profile") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    TextButton(
                        onClick = {
                            store.updateProfile(trimmedName, pendingAvatar) { ok ->
                                if (ok) onBack()
                            }
                        },
                        enabled = canSave,
                        modifier = Modifier.testTag("settings-profile-save"),
                    ) {
                        Text("Save")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(24.dp)
                .imePadding()
                .verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            ProfileAvatar(
                avatarBytes = pendingAvatar,
                name = trimmedName.ifEmpty { state.resolvedDisplayName },
                size = 96.dp,
            )

            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                FilledTonalButton(
                    onClick = {
                        photoPickerLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                        )
                    },
                ) {
                    Icon(Icons.Default.PhotoLibrary, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.size(6.dp))
                    Text("Choose Photo")
                }

                if (hasCamera) {
                    OutlinedButton(
                        onClick = {
                            val granted = ContextCompat.checkSelfPermission(
                                context,
                                Manifest.permission.CAMERA,
                            ) == PackageManager.PERMISSION_GRANTED
                            if (granted) {
                                launchCameraCapture()
                            } else {
                                cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                            }
                        },
                    ) {
                        Icon(Icons.Default.CameraAlt, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.size(6.dp))
                        Text("Take Photo")
                    }
                }
            }

            if (pendingAvatar != null) {
                TextButton(onClick = { pendingAvatar = null }) {
                    Text("Remove Photo", color = MaterialTheme.colorScheme.error)
                }
            }

            OutlinedTextField(
                value = nameInput,
                onValueChange = { nameInput = it },
                label = { Text("Display name") },
                singleLine = true,
                isError = nameTooLong,
                supportingText = {
                    Text(
                        if (nameTooLong) {
                            "Shorten your display name to 120 bytes or fewer."
                        } else {
                            "Changes propagate across all your joined workspaces."
                        }
                    )
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("settings-profile-name-input"),
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun GroupsManagementPage(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onBack: () -> Unit,
    onOpenActiveGroupDetail: () -> Unit,
    onOpenCreateGroup: () -> Unit,
    onOpenJoinGroup: () -> Unit,
) {
    var addMenuExpanded by remember { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Workspaces") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    Box {
                        IconButton(
                            onClick = { addMenuExpanded = true },
                            modifier = Modifier.testTag("settings-groups-add"),
                        ) {
                            Icon(Icons.Default.Add, contentDescription = "Create or join workspace")
                        }
                        DropdownMenu(
                            expanded = addMenuExpanded,
                            onDismissRequest = { addMenuExpanded = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("Create a Workspace") },
                                onClick = {
                                    addMenuExpanded = false
                                    onOpenCreateGroup()
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("Join a Workspace") },
                                onClick = {
                                    addMenuExpanded = false
                                    onOpenJoinGroup()
                                },
                            )
                        }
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
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(items = state.joinedGroups, key = { it.id }) { entry ->
                val isActive = entry.id == state.activeGroupId
                Card(
                    onClick = {
                        if (isActive) {
                            onOpenActiveGroupDetail()
                        } else {
                            store.switchGroup(entry.id)
                        }
                    },
                    colors = CardDefaults.cardColors(
                        containerColor = if (isActive) {
                            MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f)
                        } else {
                            MaterialTheme.colorScheme.surfaceContainerLow
                        },
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("settings-group-${entry.id}"),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = entry.name.ifBlank { "Spiti+" },
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                text = if (isActive) "Active \u00b7 Tap for Members & Properties" else "Tap to switch",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (isActive) {
                            Icon(Icons.Default.ChevronRight, contentDescription = "Workspace settings")
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun GroupDetailPage(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onBack: () -> Unit,
    onOpenMembers: () -> Unit,
    onOpenProperties: () -> Unit,
    onLeftGroup: () -> Unit,
) {
    var groupNameInput by rememberSaveable(state.activeGroupId, state.resolvedGroupTitle) {
        mutableStateOf(state.resolvedGroupTitle)
    }
    var confirmLeave by remember { mutableStateOf(false) }

    val activeMemberCount = state.roster?.choices?.size ?: 0
    val dirtyName = groupNameInput.trim().isNotEmpty() && groupNameInput.trim() != state.resolvedGroupTitle

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(state.resolvedGroupTitle, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            OutlinedTextField(
                value = groupNameInput,
                onValueChange = { groupNameInput = it },
                label = { Text("Workspace name") },
                enabled = state.canMutateGroupSettings,
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("group-name-input"),
            )
            if (dirtyName && state.canMutateGroupSettings) {
                Button(
                    onClick = { store.renameGroup(groupNameInput) },
                    modifier = Modifier.align(Alignment.End),
                ) {
                    Text("Save Workspace Name")
                }
            }

            Card(
                onClick = onOpenMembers,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("group-members-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(Icons.Default.Person, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Members", style = MaterialTheme.typography.titleMedium)
                        Text(
                            text = if (activeMemberCount == 1) "1 member" else "$activeMemberCount members",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            Card(
                onClick = onOpenProperties,
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("group-properties-row"),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(Icons.Default.Tune, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Workspace Properties", style = MaterialTheme.typography.titleMedium)
                        Text(
                            text = "${state.autoHidePropertyKeys.size} auto-hidden in note reading",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }

            HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp))

            OutlinedButton(
                onClick = { confirmLeave = true },
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("group-leave-button"),
            ) {
                Text("Leave Workspace", color = MaterialTheme.colorScheme.error)
            }
        }
    }

    if (confirmLeave && state.activeGroupId != null) {
        AlertDialog(
            onDismissRequest = { confirmLeave = false },
            title = { Text("Leave \"${state.resolvedGroupTitle}\"?") },
            text = { Text("Your local copy will be removed from this device. Ask a member for an invite to rejoin.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmLeave = false
                        store.leaveGroup(state.activeGroupId)
                        onLeftGroup()
                    },
                ) {
                    Text("Leave", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmLeave = false }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun GroupMembersPage(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onBack: () -> Unit,
) {
    val roster = state.roster
    var showHidden by remember(state.activeGroupId) { mutableStateOf(false) }
    val activeMembers = remember(roster, showHidden) {
        roster?.members.orEmpty().filter { it.active && (showHidden || !it.hidden) }
    }
    var showInviteDialog by remember(state.activeGroupId) { mutableStateOf(false) }
    var removeTarget by remember(state.activeGroupId) { mutableStateOf<HouseholdMember?>(null) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Members") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    if (showHidden || roster?.members?.any { it.active && it.hidden } == true) {
                        IconButton(onClick = { showHidden = !showHidden }) {
                            Icon(
                                imageVector = if (showHidden) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                                contentDescription = if (showHidden) "Hide hidden members" else "Show hidden members",
                            )
                        }
                    }
                    if (state.canIssueInvite) {
                        IconButton(
                            onClick = { showInviteDialog = true },
                            modifier = Modifier.testTag("group-invite-member-button"),
                        ) {
                            Icon(Icons.Default.GroupAdd, contentDescription = "Invite member")
                        }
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
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(items = activeMembers, key = { it.id }) { member ->
                val isCurrent = roster?.currentMemberId?.equals(member.id, ignoreCase = true) == true
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        ProfileAvatar(
                            avatarBytes = if (isCurrent) state.avatarBytes ?: member.avatarBytes else member.avatarBytes,
                            name = member.name,
                            size = 38.dp,
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = if (isCurrent) "${member.name} (You)" else member.name,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            val subtitle = listOfNotNull(
                                "Hidden".takeIf { member.hidden },
                                member.detail?.takeIf { it.isNotBlank() },
                                if (member.endpoints.isEmpty()) "Pending" else "${member.endpoints.size} device(s)",
                            ).joinToString(" \u00b7 ")
                            if (subtitle.isNotEmpty()) {
                                Text(
                                    text = subtitle,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        if (!isCurrent && state.canMutateGroupSettings) {
                            var showActions by remember { mutableStateOf(false) }
                            Box {
                                IconButton(onClick = { showActions = true }) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "Actions for ${member.name}")
                                }
                                DropdownMenu(expanded = showActions, onDismissRequest = { showActions = false }) {
                                    DropdownMenuItem(
                                        text = { Text(if (member.hidden) "Unhide" else "Hide") },
                                        onClick = {
                                            showActions = false
                                            store.setMemberHidden(member.id, !member.hidden)
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text("Remove", color = MaterialTheme.colorScheme.error) },
                                        onClick = {
                                            showActions = false
                                            removeTarget = member
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showInviteDialog) {
        InviteMemberDialog(
            groupTitle = state.resolvedGroupTitle,
            onIssueInvite = { name -> store.issueInviteUrl(name) },
            onDismiss = { showInviteDialog = false },
        )
    }

    val target = removeTarget
    if (target != null) {
        AlertDialog(
            onDismissRequest = { removeTarget = null },
            title = { Text("Remove ${target.name}?") },
            text = { Text("${target.name}'s devices will stop syncing with \"${state.resolvedGroupTitle}\".") },
            confirmButton = {
                TextButton(
                    onClick = {
                        removeTarget = null
                        store.removeMember(target.id)
                    },
                ) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { removeTarget = null }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun InviteMemberDialog(
    groupTitle: String,
    onIssueInvite: suspend (String) -> Result<String>,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()

    var recipientName by remember { mutableStateOf("") }
    var isIssuing by remember { mutableStateOf(false) }
    var inviteUrl by remember { mutableStateOf<String?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Invite to $groupTitle") },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                val url = inviteUrl
                if (url == null) {
                    OutlinedTextField(
                        value = recipientName,
                        onValueChange = { recipientName = it },
                        label = { Text("Member name") },
                        singleLine = true,
                        enabled = !isIssuing,
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("invite-recipient-name"),
                    )
                    if (isIssuing) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                            Text("Generating invite\u2026", style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    if (errorText != null) {
                        Text(
                            text = errorText!!,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                } else {
                    Box(
                        modifier = Modifier.fillMaxWidth(),
                        contentAlignment = Alignment.Center,
                    ) {
                        QrCodeImage(
                            content = url,
                            contentDescription = "Invite QR code for $recipientName",
                            size = 200.dp,
                            modifier = Modifier.testTag("invite-qr-image"),
                        )
                    }
                    Text(
                        text = url,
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
                                clipboard.setText(AnnotatedString(url))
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
                                    putExtra(Intent.EXTRA_TEXT, url)
                                }
                                context.startActivity(Intent.createChooser(sendIntent, "Share Spiti+ invite"))
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Icon(Icons.Default.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.size(4.dp))
                            Text("Share")
                        }
                    }
                }
            }
        },
        confirmButton = {
            if (inviteUrl == null) {
                TextButton(
                    enabled = !isIssuing && recipientName.isNotBlank(),
                    onClick = {
                        isIssuing = true
                        errorText = null
                        scope.launch {
                            val res = onIssueInvite(recipientName)
                            isIssuing = false
                            res.onSuccess { inviteUrl = it }
                                .onFailure { errorText = it.message ?: "Couldn't issue invite." }
                        }
                    },
                    modifier = Modifier.testTag("invite-create-button"),
                ) {
                    Text("Create Invite")
                }
            } else {
                TextButton(onClick = onDismiss) {
                    Text("Done")
                }
            }
        },
        dismissButton = if (inviteUrl == null) {
            {
                TextButton(onClick = onDismiss, enabled = !isIssuing) {
                    Text("Cancel")
                }
            }
        } else {
            null
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun GroupPropertiesPage(
    state: WorkspaceUiState,
    store: WorkspaceStore,
    onBack: () -> Unit,
) {
    var newKey by rememberSaveable { mutableStateOf("") }
    val hiddenLower = remember(state.autoHidePropertyKeys) {
        state.autoHidePropertyKeys.map { it.lowercase(Locale.ROOT) }.toSet()
    }
    val suggested = remember(state.index.summaryPropertyKeys, hiddenLower) {
        state.index.summaryPropertyKeys.filterNot { it.lowercase(Locale.ROOT) in hiddenLower }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Workspace Properties") },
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
            item(key = "header-desc") {
                Text(
                    text = "Hide these frontmatter property keys by default in note reading mode for everyone in this workspace.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            item(key = "add-property-row") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    OutlinedTextField(
                        value = newKey,
                        onValueChange = { newKey = it },
                        label = { Text("Property key") },
                        singleLine = true,
                        enabled = state.canMutateGroupSettings,
                        modifier = Modifier
                            .weight(1f)
                            .testTag("group-property-add-input"),
                    )
                    Button(
                        enabled = state.canMutateGroupSettings && newKey.isNotBlank(),
                        onClick = {
                            val trimmed = newKey.trim()
                            if (trimmed.isNotEmpty()) {
                                store.setAutoHidePropertyKeys(state.autoHidePropertyKeys + trimmed)
                                newKey = ""
                            }
                        },
                        modifier = Modifier.testTag("group-property-add-button"),
                    ) {
                        Text("Add")
                    }
                }
            }

            item(key = "hidden-header") {
                Text(
                    text = "Hidden by Default",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            if (state.autoHidePropertyKeys.isEmpty()) {
                item(key = "hidden-empty") {
                    Text(
                        text = "None",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            } else {
                items(items = state.autoHidePropertyKeys, key = { "hidden-$it" }) { key ->
                    Surface(
                        color = MaterialTheme.colorScheme.surfaceContainerLow,
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(text = key, style = MaterialTheme.typography.bodyMedium)
                            if (state.canMutateGroupSettings) {
                                IconButton(
                                    onClick = {
                                        store.setAutoHidePropertyKeys(
                                            state.autoHidePropertyKeys.filterNot {
                                                it.equals(key, ignoreCase = true)
                                            }
                                        )
                                    },
                                    modifier = Modifier.size(30.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Delete,
                                        contentDescription = "Remove $key",
                                        tint = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.size(18.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (suggested.isNotEmpty()) {
                item(key = "suggested-keys") {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = "Used in This Workspace",
                            style = MaterialTheme.typography.labelLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            suggested.forEach { key ->
                                AssistChip(
                                    enabled = state.canMutateGroupSettings,
                                    onClick = {
                                        store.setAutoHidePropertyKeys(state.autoHidePropertyKeys + key)
                                    },
                                    label = { Text("+ $key") },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
