package io.f7z.spiti

import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.state.AgentStore
import io.f7z.spiti.state.ExternalLinkPrompt
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.ui.onboarding.OnboardingScreen
import io.f7z.spiti.ui.settings.SettingsScreen
import io.f7z.spiti.ui.shell.WorkspaceShellScreen
import io.f7z.spiti.ui.theme.SpitiTheme

class MainActivity : ComponentActivity() {

    private lateinit var store: WorkspaceStore
    private lateinit var agentStore: AgentStore
    private var deepLinkSignal by mutableIntStateOf(0)
    private var commandPaletteRequested by mutableStateOf(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as SpitiApplication
        store = app.workspaceStore
        agentStore = app.agentStore
        routeIntent(intent)

        setContent {
            val state by store.uiState.collectAsState()
            val appearance = state.resolvedAppearance()
            var showingSettings by rememberSaveable { mutableStateOf(false) }

            LaunchedEffect(deepLinkSignal) {
                if (deepLinkSignal > 0) {
                    showingSettings = false
                }
            }

            LaunchedEffect(commandPaletteRequested) {
                if (commandPaletteRequested) showingSettings = false
            }

            SpitiTheme(appearance = appearance) {
                SpitiAppRoot(
                    store = store,
                    agentStore = agentStore,
                    showingSettings = showingSettings,
                    commandPaletteRequested = commandPaletteRequested,
                    onCommandPaletteHandled = { commandPaletteRequested = false },
                    onOpenSettings = { showingSettings = true },
                    onCloseSettings = { showingSettings = false },
                )
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_P && (event.isCtrlPressed || event.isMetaPressed) &&
            !event.isShiftPressed && !event.isAltPressed &&
            ::store.isInitialized && store.uiState.value.activeGroupId != null
        ) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) commandPaletteRequested = true
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        routeIntent(intent)
    }

    private fun routeIntent(intent: Intent?) {
        val dataUrl = intent?.data?.toString() ?: return
        if (NotesInviteLinkParser.parse(dataUrl) != null) {
            deepLinkSignal++
        }
        store.handleIncomingLink(dataUrl)
    }
}

@Composable
private fun SpitiAppRoot(
    store: WorkspaceStore,
    agentStore: AgentStore,
    showingSettings: Boolean,
    commandPaletteRequested: Boolean,
    onCommandPaletteHandled: () -> Unit,
    onOpenSettings: () -> Unit,
    onCloseSettings: () -> Unit,
) {
    val state by store.uiState.collectAsState()

    LaunchedEffect(state.activeGroupId) {
        agentStore.configure(
            groupId = state.activeGroupId,
            peer = store.activeLocalNotesOrNull(),
            cacheDirectory = store.activeGroupDirOrNull(),
        )
    }

    when {
        !state.isInitialized -> {
            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator()
            }
        }
        state.needsOnboarding -> {
            OnboardingScreen(
                existingDisplayName = state.displayName,
                isBusy = state.isBusy,
                errorMessage = state.errorMessage,
                onDismissError = { store.clearError() },
                onCreateGroup = { groupName, displayName ->
                    store.createGroup(groupName, displayName)
                },
                onJoinOrPair = { input ->
                    store.joinOrPairByInput(input)
                },
            )
        }
        showingSettings -> {
            SettingsScreen(
                store = store,
                agentStore = agentStore,
                state = state,
                onClose = onCloseSettings,
            )
        }
        else -> {
            WorkspaceShellScreen(
                store = store,
                agentStore = agentStore,
                state = state,
                onOpenSettings = onOpenSettings,
                commandPaletteRequested = commandPaletteRequested,
                onCommandPaletteHandled = onCommandPaletteHandled,
            )
        }
    }

    val prompt = state.externalPrompt
    if (prompt != null) {
        when (prompt) {
            is ExternalLinkPrompt.ConfirmJoin -> {
                AlertDialog(
                    onDismissRequest = { store.dismissExternalPrompt() },
                    title = { Text("Join \"${prompt.groupName}\"?") },
                    text = {
                        Text("You'll switch to \"${prompt.groupName}\" while keeping your other groups in Settings.")
                    },
                    confirmButton = {
                        TextButton(onClick = { store.confirmExternalPrompt() }) {
                            Text("Join")
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = { store.dismissExternalPrompt() }) {
                            Text("Cancel")
                        }
                    },
                )
            }
            is ExternalLinkPrompt.ConfirmSwitch -> {
                AlertDialog(
                    onDismissRequest = { store.dismissExternalPrompt() },
                    title = { Text("Already in \"${prompt.entry.name}\"") },
                    text = { Text("Switch to \"${prompt.entry.name}\" now?") },
                    confirmButton = {
                        TextButton(onClick = { store.confirmExternalPrompt() }) {
                            Text("Switch")
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = { store.dismissExternalPrompt() }) {
                            Text("Cancel")
                        }
                    },
                )
            }
        }
    }
}
