package io.f7z.spiti.ui.onboarding

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.f7z.spiti.ui.theme.spitiPrimaryActionColors
import io.f7z.spiti.state.WorkspaceStore

private enum class OnboardingStep {
    WELCOME,
    CREATE_GROUP,
    JOIN_GROUP,
}

@Composable
fun OnboardingScreen(
    existingDisplayName: String,
    isBusy: Boolean,
    errorMessage: String?,
    onDismissError: () -> Unit,
    onCreateGroup: (groupName: String, displayName: String) -> Unit,
    onJoinOrPair: (rawInput: String) -> Unit,
) {
    var step by rememberSaveable { mutableStateOf(OnboardingStep.WELCOME) }
    val returnToWelcome = { step = OnboardingStep.WELCOME }
    BackHandler(enabled = step != OnboardingStep.WELCOME) {
        if (!isBusy) returnToWelcome()
    }

    when (step) {
        OnboardingStep.WELCOME -> {
            WelcomeStep(
                isBusy = isBusy,
                onSelectCreate = { step = OnboardingStep.CREATE_GROUP },
                onSelectJoin = { step = OnboardingStep.JOIN_GROUP },
            )
        }
        OnboardingStep.CREATE_GROUP -> {
            CreateGroupScreen(
                existingProfileName = existingDisplayName,
                isBusy = isBusy,
                onBack = returnToWelcome,
                onCreate = { groupName, displayName ->
                    onCreateGroup(groupName, displayName)
                },
            )
        }
        OnboardingStep.JOIN_GROUP -> {
            JoinGroupScreen(
                isBusy = isBusy,
                onBack = returnToWelcome,
                onJoinInput = { link -> onJoinOrPair(link) },
            )
        }
    }

    if (errorMessage != null) {
        AlertDialog(
            onDismissRequest = onDismissError,
            title = { Text("Spiti+") },
            text = { Text(errorMessage) },
            confirmButton = {
                TextButton(onClick = onDismissError) {
                    Text("OK")
                }
            },
        )
    }
}

@Composable
private fun WelcomeStep(
    isBusy: Boolean,
    onSelectCreate: () -> Unit,
    onSelectJoin: () -> Unit,
) {
    Scaffold { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 24.dp),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = 380.dp)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(24.dp),
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Surface(
                        color = MaterialTheme.colorScheme.primaryContainer,
                        shape = MaterialTheme.shapes.extraLarge,
                        modifier = Modifier.size(76.dp),
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Default.Home,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(38.dp),
                            )
                        }
                    }
                    Text(
                        text = "Spiti+",
                        style = MaterialTheme.typography.headlineLarge,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                    )
                    Text(
                        text = "Shared notes for your household.",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
                }

                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Button(
                        colors = spitiPrimaryActionColors(),
                        onClick = onSelectCreate,
                        enabled = !isBusy,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(52.dp)
                            .testTag("onboarding-create-group"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.AddCircle,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                        Spacer(Modifier.size(8.dp))
                        Text("Create a Workspace")
                    }

                    FilledTonalButton(
                        onClick = onSelectJoin,
                        enabled = !isBusy,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(52.dp)
                            .testTag("onboarding-join-group"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.QrCodeScanner,
                            contentDescription = null,
                            modifier = Modifier.size(20.dp),
                        )
                        Spacer(Modifier.size(8.dp))
                        Text("Join a Workspace")
                    }
                }

                if (isBusy) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.5.dp)
                        Text("Joining workspace\u2026", style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CreateGroupScreen(
    existingProfileName: String,
    isBusy: Boolean,
    onBack: () -> Unit,
    onCreate: (groupName: String, displayName: String) -> Unit,
) {
    val existingTrimmed = existingProfileName.trim()
    val needsProfileName = existingTrimmed.isEmpty()
    var groupName by rememberSaveable { mutableStateOf("") }
    var displayName by rememberSaveable { mutableStateOf(existingTrimmed) }

    val trimmedGroup = groupName.trim()
    val effectiveDisplay = if (needsProfileName) displayName.trim() else existingTrimmed
    val groupTooLong = trimmedGroup.toByteArray(Charsets.UTF_8).size > WorkspaceStore.MAX_NAME_UTF8_BYTES
    val displayTooLong = needsProfileName &&
        effectiveDisplay.toByteArray(Charsets.UTF_8).size > WorkspaceStore.MAX_NAME_UTF8_BYTES
    val canCreate = !isBusy &&
        trimmedGroup.isNotEmpty() &&
        effectiveDisplay.isNotEmpty() &&
        !groupTooLong &&
        !displayTooLong

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Create a Workspace") },
                navigationIcon = {
                    IconButton(onClick = onBack, enabled = !isBusy) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    TextButton(
                        onClick = { onCreate(trimmedGroup, effectiveDisplay) },
                        enabled = canCreate,
                        modifier = Modifier.testTag("create-group-submit"),
                    ) {
                        Text("Create")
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
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                text = "Workspace",
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            OutlinedTextField(
                value = groupName,
                onValueChange = { groupName = it },
                label = { Text("Workspace name") },
                singleLine = true,
                enabled = !isBusy,
                isError = groupTooLong,
                supportingText = if (groupTooLong) {
                    { Text("Shorten the workspace name to continue.") }
                } else {
                    null
                },
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.Words,
                    imeAction = if (needsProfileName) ImeAction.Next else ImeAction.Done,
                ),
                keyboardActions = KeyboardActions(
                    onDone = {
                        if (canCreate) onCreate(trimmedGroup, effectiveDisplay)
                    },
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("create-group-name"),
            )

            if (needsProfileName) {
                Text(
                    text = "Your Profile",
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedTextField(
                    value = displayName,
                    onValueChange = { displayName = it },
                    label = { Text("Your name") },
                    singleLine = true,
                    enabled = !isBusy,
                    isError = displayTooLong,
                    supportingText = {
                        Text(
                            if (displayTooLong) {
                                "Shorten your display name to continue."
                            } else {
                                "Used across all your workspaces in member rosters, changes, and live editing."
                            }
                        )
                    },
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Words,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(
                        onDone = {
                            if (canCreate) onCreate(trimmedGroup, effectiveDisplay)
                        },
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("create-group-display-name"),
                )
            }

            if (isBusy) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.5.dp)
                    Text("Creating workspace\u2026", style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun JoinGroupScreen(
    isBusy: Boolean,
    onBack: () -> Unit,
    onJoinInput: (String) -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    var manualLink by rememberSaveable { mutableStateOf("") }
    var showScanner by rememberSaveable { mutableStateOf(false) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Join a Workspace") },
                navigationIcon = {
                    IconButton(onClick = onBack, enabled = !isBusy) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    if (manualLink.isNotBlank()) {
                        TextButton(
                            onClick = { onJoinInput(manualLink) },
                            enabled = !isBusy,
                            modifier = Modifier.testTag("join-submit"),
                        ) {
                            Text("Join")
                        }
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
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            FilledTonalButton(
                onClick = { showScanner = true },
                enabled = !isBusy,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(50.dp)
                    .testTag("join-scan-qr"),
            ) {
                Icon(Icons.Default.QrCodeScanner, contentDescription = null)
                Spacer(Modifier.size(8.dp))
                Text("Scan invite QR code")
            }

            OutlinedTextField(
                value = manualLink,
                onValueChange = { manualLink = it },
                label = { Text("Invite or pairing link") },
                placeholder = { Text("https://notes.f7z.io/invite#peer...") },
                enabled = !isBusy,
                singleLine = true,
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Uri,
                    imeAction = ImeAction.Done,
                ),
                keyboardActions = KeyboardActions(
                    onDone = {
                        if (manualLink.isNotBlank() && !isBusy) {
                            onJoinInput(manualLink)
                        }
                    },
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("join-link-input"),
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                OutlinedButton(
                    onClick = {
                        val text = clipboard.getText()?.text.orEmpty()
                        if (text.isNotBlank()) {
                            manualLink = text
                            onJoinInput(text)
                        }
                    },
                    enabled = !isBusy,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("join-paste-link"),
                ) {
                    Icon(Icons.Default.ContentPaste, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.size(6.dp))
                    Text("Paste link")
                }

                Button(
                    onClick = { onJoinInput(manualLink) },
                    enabled = !isBusy && manualLink.isNotBlank(),
                    modifier = Modifier.weight(1f),
                ) {
                    Text("Join")
                }
            }

            if (isBusy) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.5.dp)
                    Text("Connecting to peer\u2026", style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
    }

    if (showScanner) {
        QrScannerDialog(
            title = "Scan Invite or Pairing QR",
            onDismiss = { showScanner = false },
            onScannedValidLink = { scanned ->
                onJoinInput(scanned)
                true
            },
        )
    }
}
