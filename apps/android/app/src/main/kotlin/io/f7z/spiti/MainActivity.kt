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
import io.f7z.spiti.state.ExternalLinkPrompt
import io.f7z.spiti.state.WorkspaceStore
import io.f7z.spiti.ui.commands.LauncherShortcutRequest
import io.f7z.spiti.ui.commands.WorkspaceHotkeys
import io.f7z.spiti.ui.onboarding.OnboardingScreen
import io.f7z.spiti.ui.settings.SettingsScreen
import io.f7z.spiti.ui.shell.WorkspaceShellScreen
import io.f7z.spiti.ui.theme.SpitiTheme

class MainActivity : ComponentActivity() {

    private lateinit var store: WorkspaceStore
    private var deepLinkSignal by mutableIntStateOf(0)
    private lateinit var hotkeys: WorkspaceHotkeys
    private var shortcutRequest by mutableStateOf<LauncherShortcutRequest?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as SpitiApplication
        store = app.workspaceStore
        hotkeys = WorkspaceHotkeys(store.localStore, this)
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

            LaunchedEffect(shortcutRequest) {
                if (shortcutRequest != null) showingSettings = false
            }

            SpitiTheme(appearance = appearance) {
                SpitiAppRoot(
                    store = store,
                    showingSettings = showingSettings,
                    hotkeys = hotkeys,
                    shortcutRequest = shortcutRequest,
                    onShortcutHandled = { shortcutRequest = null },
                    onOpenSettings = { showingSettings = true },
                    onCloseSettings = { showingSettings = false },
                )
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (::hotkeys.isInitialized && store.uiState.value.activeGroupId != null &&
            hotkeys.handle(event) { shortcutRequest = LauncherShortcutRequest(it) }
        ) return true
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
    showingSettings: Boolean,
    hotkeys: WorkspaceHotkeys,
    shortcutRequest: LauncherShortcutRequest?,
    onShortcutHandled: () -> Unit,
    onOpenSettings: () -> Unit,
    onCloseSettings: () -> Unit,
) {
    val state by store.uiState.collectAsState()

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
                state = state,
                hotkeys = hotkeys,
                onClose = onCloseSettings,
            )
        }
        else -> {
            WorkspaceShellScreen(
                store = store,
                state = state,
                onOpenSettings = onOpenSettings,
                hotkeys = hotkeys,
                shortcutRequest = shortcutRequest,
                onShortcutHandled = onShortcutHandled,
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
