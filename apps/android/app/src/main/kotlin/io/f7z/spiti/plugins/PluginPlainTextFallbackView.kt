package io.f7z.spiti.plugins

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import io.f7z.spiti.pluginkit.PluginArtifactPayload

/**
 * Fallback viewer for mounted virtual plugin resources when no custom UI renderer handles
 * the resource kind. Reads the payload asynchronously and displays UTF-8 text safely.
 */
@Composable
fun PluginPlainTextFallbackView(
    logicalPath: String,
    resourceKind: String,
    host: SpitiPluginHost,
    modifier: Modifier = Modifier,
) {
    var payload by remember(logicalPath) { mutableStateOf<PluginArtifactPayload?>(null) }
    var errorMessage by remember(logicalPath) { mutableStateOf<String?>(null) }
    var reloadNonce by remember(logicalPath) { mutableStateOf(0) }

    LaunchedEffect(logicalPath, reloadNonce) {
        errorMessage = null
        try {
            payload = host.readVirtualResource(logicalPath)
        } catch (e: Throwable) {
            errorMessage = e.message ?: "Unable to read virtual resource"
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .testTag("plugin-plain-text-fallback"),
    ) {
        when {
            errorMessage != null -> {
                Column(
                    modifier = Modifier.align(Alignment.Center).padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        text = errorMessage.orEmpty(),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.error,
                    )
                    OutlinedButton(onClick = { reloadNonce += 1 }) {
                        Text("Retry")
                    }
                }
            }
            payload == null -> {
                CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            }
            else -> {
                val loaded = payload!!
                val body = remember(loaded) {
                    loaded.bytes.toString(Charsets.UTF_8)
                }
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Surface(
                        tonalElevation = 1.dp,
                        shape = MaterialTheme.shapes.small,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = "$logicalPath  •  $resourceKind (${loaded.contentType})",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        )
                    }
                    SelectionContainer {
                        Text(
                            text = body.ifBlank { "(empty)" },
                            style = MaterialTheme.typography.bodyMedium,
                            fontFamily = FontFamily.Monospace,
                        )
                    }
                }
            }
        }
    }
}
