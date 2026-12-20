package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.PathQuickActions
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.ZoneId
import uniffi.notes_peer.TemplateBindings
import uniffi.notes_peer.TemplateDraftProperty
import uniffi.notes_peer.MemberPropertyChoice
import uniffi.notes_peer.TemplatePropertyContext
import uniffi.notes_peer.applyTemplateDraftProperties
import uniffi.notes_peer.quickActionFallbackName
import uniffi.notes_peer.renderTemplateDraft
import uniffi.notes_peer.templateDraftName

private fun ResolvedQuickAction.canLaunchInWorkspace(): Boolean = action.templatePath == null

// Filter after scope resolution so an unsupported override still shadows its inherited action.
internal fun List<ResolvedQuickAction>.launchableInWorkspace(): List<ResolvedQuickAction> =
    filter { it.canLaunchInWorkspace() }

fun prepareQuickActionDraft(
    state: WorkspaceUiState,
    resolved: ResolvedQuickAction,
): NewNoteDraft? {
    if (!resolved.canLaunchInWorkspace()) return null

    val anchor = PathQuickActions.targetDirectory("", resolved.anchor).orEmpty()
    val anchorSlug = anchor.substringAfterLast('/')
    val catalog = WorkspacePath.Catalog(state.notesMap.keys)
    val anchorTitle = if (anchor.isEmpty()) {
        state.activeGroupName.trim().ifEmpty { "Home" }
    } else {
        catalog.resolveLogical(resolved.anchor)?.let(state.notesMap::get)
            ?.let(::NoteDocument)?.title?.takeIf(String::isNotBlank) ?: anchorSlug
    }
    val now = Instant.now()
    val bindings = TemplateBindings(
        anchorTitle = anchorTitle,
        anchorSlug = anchorSlug,
        userName = state.resolvedDisplayName,
        unixSeconds = now.epochSecond,
        utcOffsetSeconds = ZoneId.systemDefault().rules.getOffset(now).totalSeconds,
        variables = emptyMap(),
    )
    val rendered = renderTemplateDraft(
        templateBody = null, inlineBody = resolved.action.bodyTemplate,
        titleOverride = null, actionTitle = resolved.action.defaultTitle, bindings = bindings,
    )
    val roster = state.roster
    val datePattern = (DateFormat.getDateInstance(DateFormat.SHORT) as? SimpleDateFormat)?.toPattern()
    val monthFirst = datePattern?.let { it.indexOf('M') in 0 until it.indexOf('d') } ?: false
    val markdown = applyTemplateDraftProperties(
        markdown = rendered.markdown,
        properties = resolved.action.properties.mapNotNull { property ->
            property.defaultValue?.let { TemplateDraftProperty(property.key, it, null) }
        },
        bindings = bindings,
        context = TemplatePropertyContext(
            registry = state.index.propertyRegistry.typesByNormalizedKey.mapValues { it.value.wireName },
            members = roster?.let { household ->
                household.choices.map { MemberPropertyChoice(it.name, it.choiceLabel(household), it.reference(household)) }
            }.orEmpty(),
            currentMemberReference = roster?.let { it.currentMember?.reference(it) },
            monthFirst = monthFirst,
        ),
        templateBacked = false,
    )
    val fallbackName = quickActionFallbackName(resolved.action.name)
    val slug = WorkspacePath.slugify(templateDraftName(rendered.title, fallbackName))
    val title = rendered.title.ifBlank { resolved.action.name.trim().ifEmpty { "New Note" } }
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = slug.ifEmpty { "note" },
        initialMarkdown = markdown,
        displayTitle = title,
    )
}
