package io.f7z.spiti.ui.commands

import androidx.compose.runtime.staticCompositionLocalOf
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState

val LocalQuickActionPropertyChoices = staticCompositionLocalOf<Map<String, List<String>>> { emptyMap() }

fun prepareQuickActionDraft(
    state: WorkspaceUiState,
    resolved: ResolvedQuickAction,
): NewNoteDraft {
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
    val title = NoteDocument(rendered.markdown).title?.takeIf(String::isNotBlank)
        ?: resolved.action.name.trim().ifEmpty { "New Note" }
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = rendered.slug.ifEmpty { "note" },
        initialMarkdown = rendered.markdown,
        displayTitle = title,
    )
}
