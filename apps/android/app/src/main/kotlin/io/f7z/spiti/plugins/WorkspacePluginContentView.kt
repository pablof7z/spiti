package io.f7z.spiti.plugins

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import uniffi.notes_peer.FfiResolvedPath

/**
 * Resolves a mounted plugin path via `LocalNotes.resolvePath` and renders the appropriate
 * plugin UI, plain-text fallback, or `UnavailablePluginView`. Enforces real-note precedence
 * by redirecting immediately if a real Loro note exists at `logicalPath`.
 */
@Composable
fun WorkspacePluginContentView(
    logicalPath: String,
    host: SpitiPluginHost,
    onRedirectToRealNote: (storagePath: String) -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val hostState by host.state.collectAsState()
    var resolved by remember(logicalPath) { mutableStateOf<FfiResolvedPath?>(null) }
    var isLoading by remember(logicalPath) { mutableStateOf(true) }

    LaunchedEffect(logicalPath, hostState.enabledPluginIds, hostState.mounts) {
        isLoading = true
        val next = host.resolvePath(logicalPath)
        resolved = next
        isLoading = false
        if (next is FfiResolvedPath.Loro) {
            onRedirectToRealNote(next.storagePath)
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        when {
            isLoading -> {
                CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            }
            resolved is FfiResolvedPath.Plugin -> {
                val p = resolved as FfiResolvedPath.Plugin
                val customView = host.makeResourceView(p.resourceKind, p.logicalPath)
                if (customView != null) {
                    customView()
                } else {
                    PluginPlainTextFallbackView(
                        logicalPath = p.logicalPath,
                        resourceKind = p.resourceKind,
                        host = host,
                    )
                }
            }
            resolved is FfiResolvedPath.UnavailablePlugin -> {
                val u = resolved as FfiResolvedPath.UnavailablePlugin
                UnavailablePluginView(
                    pluginId = u.pluginId,
                    displayName = host.displayName(u.pluginId),
                    logicalPath = u.logicalPath,
                    reason = u.reason,
                    onEnableInGroup = {
                        runCatching { host.setPluginEnabled(u.pluginId, enabled = true) }
                    },
                    onOpenSettings = onOpenSettings,
                )
            }
            resolved is FfiResolvedPath.Loro -> {
                CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            }
            else -> {
                Text(
                    text = "Path not found: $logicalPath",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.Center).padding(24.dp),
                )
            }
        }
    }
}
