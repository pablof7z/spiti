package io.f7z.spiti.ui.commands

import androidx.compose.runtime.staticCompositionLocalOf
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.WorkspaceStore

val LocalQuickActionPropertyChoices = staticCompositionLocalOf<Map<String, List<String>>> { emptyMap() }

suspend fun createQuickActionNote(
    store: WorkspaceStore,
    groupId: String,
    resolved: ResolvedQuickAction,
): String {
    val state = store.uiState.value
    check(state.activeGroupId == groupId && state.canMutateGroupSettings) { "Open the group again to run this action." }
    fun markdownAt(path: String): String? =
        state.notesMap.entries.firstOrNull { it.key.equals(path, ignoreCase = true) }?.value

    val anchor = PathQuickActions.targetDirectory("", resolved.anchor).orEmpty()
    val anchorSlug = anchor.substringAfterLast('/')
    val anchorTitle = if (anchor.isEmpty()) {
        state.activeGroupName.trim().ifEmpty { "Home" }
    } else {
        listOf("$anchor/README.md", "$anchor.md").firstNotNullOfOrNull { path ->
            markdownAt(path)?.let(::NoteDocument)?.title?.takeIf(String::isNotBlank)
        } ?: anchorSlug
    }
    val template = resolved.action.templatePath?.let {
        PathQuickActions.templateCandidates(it, resolved.definedAt, resolved.anchor).firstNotNullOfOrNull(::markdownAt)
    }
    val rendered = PathQuickActions.render(
        resolved.action, template, PathQuickActions.RenderContext(
            anchorTitle, anchorSlug, state.resolvedDisplayName, state.roster,
        ),
    )
    val occupied = state.notesMap.keys.mapTo(HashSet()) { it.lowercase(java.util.Locale.ROOT) }
    val directory = resolved.targetDirectory.let { if (it.isEmpty()) "" else "$it/" }
    val slug = rendered.slug.takeIf { WorkspacePath.normalize("$directory$it.md") != null } ?: "note"
    for (index in 1..occupied.size + 20) {
        val suffix = if (index == 1) "" else "-$index"
        val path = WorkspacePath.normalize("$directory$slug$suffix.md")
            ?: error("Choose a shorter destination folder.")
        if (path.lowercase(java.util.Locale.ROOT) !in occupied && store.createNoteIfAbsent(groupId, path, rendered.markdown)) {
            return path
        }
    }
    error("Couldn't find an unused name for the new note.")
}
