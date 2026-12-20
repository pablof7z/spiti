package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import uniffi.notes_peer.TemplateBindings
import uniffi.notes_peer.renderTemplateDraft
import uniffi.notes_peer.substituteTemplateText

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
    val now = Instant.now()
    val bindings = TemplateBindings(
        builtIns = mapOf(
            "date" to now.atZone(ZoneId.systemDefault()).toLocalDate().toString(),
            "datetime" to now.truncatedTo(ChronoUnit.SECONDS).toString(),
            "parent" to anchorTitle,
            "parent_slug" to anchorSlug,
            "user" to state.resolvedDisplayName,
        ),
        variables = emptyMap(),
    )
    val rendered = renderTemplateDraft(
        templateBody = null, inlineBody = resolved.action.bodyTemplate,
        titleOverride = null, actionTitle = resolved.action.defaultTitle, bindings = bindings,
    )
    val markdown = PathQuickActions.applyProperties(resolved.action, rendered.markdown, state.roster) {
        substituteTemplateText(it, bindings, null)
    }
    val fallbackName = resolved.action.name.replace(Regex("""^(?i:new|add|create)\s+"""), "")
    val slug = WorkspacePath.slugify(rendered.title).ifEmpty { WorkspacePath.slugify(fallbackName) }
    val title = rendered.title.ifBlank { resolved.action.name.trim().ifEmpty { "New Note" } }
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = slug.ifEmpty { "note" },
        initialMarkdown = markdown,
        displayTitle = title,
    )
}
