package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState

private fun ResolvedQuickAction.canLaunchInWorkspace(): Boolean = action.templatePath == null

// Filter after scope resolution so an unsupported override still shadows its inherited action.
internal fun List<ResolvedQuickAction>.launchableInWorkspace(): List<ResolvedQuickAction> =
    filter { it.canLaunchInWorkspace() }

fun prepareQuickActionDraft(
    state: WorkspaceUiState,
    resolved: ResolvedQuickAction,
): NewNoteDraft? {
    if (!resolved.canLaunchInWorkspace()) return null

    fun markdownAt(path: String): String? =
        state.notesMap.entries.firstOrNull { it.key.equals(path, ignoreCase = true) }?.value

    val anchor = PathQuickActions.targetDirectory("", resolved.anchor).orEmpty()
    val anchorSlug = anchor.substringAfterLast('/')
    val anchorTitle = if (anchor.isEmpty()) {
        state.activeGroupName.trim().ifEmpty { "Home" }
    } else {
        listOf(WorkspacePath.folderReadmePath(anchor), "$anchor.md").firstNotNullOfOrNull { path ->
            markdownAt(path)?.let(::NoteDocument)?.title?.takeIf(String::isNotBlank)
        } ?: anchorSlug
    }
    val rendered = PathQuickActions.render(
        resolved.action, PathQuickActions.RenderContext(
            anchorTitle, anchorSlug, state.resolvedDisplayName, state.roster,
        ),
    )
    val title = NoteDocument(rendered.markdown).title?.takeIf(String::isNotBlank)
        ?: resolved.action.name.trim().ifEmpty { "New Note" }
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = rendered.slug.ifEmpty { "note" },
        initialMarkdown = rendered.markdown,
        displayTitle = title,
    )
}
