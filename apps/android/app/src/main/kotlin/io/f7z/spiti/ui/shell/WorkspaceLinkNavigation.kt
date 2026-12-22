package io.f7z.spiti.ui.shell

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalUriHandler
import uniffi.notes_peer.workspaceLinkOpenableUri

@Composable
internal fun rememberWorkspaceExternalLinkOpener(): (String) -> Unit {
    val uriHandler = LocalUriHandler.current
    return remember(uriHandler) {
        { target: String ->
            val url = workspaceLinkOpenableUri(target)
            if (url != null) {
                runCatching { uriHandler.openUri(url) }
            }
        }
    }
}
