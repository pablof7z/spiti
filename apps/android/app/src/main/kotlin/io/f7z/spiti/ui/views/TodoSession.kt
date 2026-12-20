package io.f7z.spiti.ui.views

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import io.f7z.spiti.domain.views.WorkspaceTodoItem
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Keeps recent completions local to the current view and prevents overlapping writes to a note. */
internal class TodoSession(private val scope: CoroutineScope) {
    var completedIds by mutableStateOf(emptySet<String>())
        private set
    private val changedMessage = "The todo changed. Review the note and try again."
    private var pendingPaths by mutableStateOf(emptySet<String>())

    fun allowedItems(matches: Set<String>?): Set<String>? = matches?.plus(completedIds)

    fun canToggle(item: WorkspaceTodoItem): Boolean = item.pagePath !in pendingPaths

    fun toggle(
        item: WorkspaceTodoItem,
        expectedSource: String?,
        write: suspend (String, String, Int) -> Int?,
        onError: (String) -> Unit,
    ) {
        if (!canToggle(item)) return
        if (expectedSource == null) {
            onError(changedMessage)
            return
        }
        pendingPaths = pendingPaths + item.pagePath
        scope.launch {
            try {
                val line = write(item.pagePath, expectedSource, item.lineLocation)
                if (line == null) {
                    onError(changedMessage)
                } else {
                    completedIds = item.retainCompletion(completedIds, line)
                }
            } finally {
                pendingPaths = pendingPaths - item.pagePath
            }
        }
    }
}

@Composable
internal fun rememberTodoSession(vararg keys: Any?): TodoSession {
    val scope = rememberCoroutineScope()
    return remember(*keys) { TodoSession(scope) }
}
