package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.ZoneId
import uniffi.notes_peer.TemplateBindings
import uniffi.notes_peer.TemplateDraftProperty
import uniffi.notes_peer.MemberPropertyChoice
import uniffi.notes_peer.PropertyInputContext
import uniffi.notes_peer.TemplatePropertyContext
import uniffi.notes_peer.TemplateDraftRequest
import uniffi.notes_peer.quickActionFallbackName
import uniffi.notes_peer.renderTemplateDraft
import uniffi.notes_peer.resolveWorkspaceScope

private fun ResolvedQuickAction.canLaunchInWorkspace(): Boolean = action.templatePath == null

// Filter after scope resolution so an unsupported override still shadows its inherited action.
internal fun List<ResolvedQuickAction>.launchableInWorkspace(): List<ResolvedQuickAction> =
    filter { it.canLaunchInWorkspace() }

fun prepareQuickActionDraft(
    state: WorkspaceUiState,
    resolved: ResolvedQuickAction,
): NewNoteDraft? {
    if (!resolved.canLaunchInWorkspace()) return null

    val anchor = resolveWorkspaceScope(resolved.anchor, state.notesMap.keys.toList()) ?: return null
    val anchorTitle = if (anchor.directory.isEmpty()) {
        state.activeGroupName.trim().ifEmpty { "Home" }
    } else {
        anchor.ownerStoragePath?.let(state.notesMap::get)
            ?.let(::NoteDocument)?.title?.takeIf(String::isNotBlank) ?: anchor.leaf
    }
    val now = Instant.now()
    val bindings = TemplateBindings(
        anchorTitle = anchorTitle,
        anchorSlug = anchor.leaf,
        userName = state.resolvedDisplayName,
        unixSeconds = now.epochSecond,
        utcOffsetSeconds = ZoneId.systemDefault().rules.getOffset(now).totalSeconds,
        variables = emptyMap(),
    )
    val roster = state.roster
    val datePattern = (DateFormat.getDateInstance(DateFormat.SHORT) as? SimpleDateFormat)?.toPattern()
    val monthFirst = datePattern?.let { it.indexOf('M') in 0 until it.indexOf('d') } ?: false
    val rendered = renderTemplateDraft(
        request = TemplateDraftRequest(
            template = null, inlineBody = resolved.action.bodyTemplate,
            titleOverride = null, actionTitle = resolved.action.defaultTitle,
            fallbackName = quickActionFallbackName(resolved.action.name),
            properties = resolved.action.properties.mapNotNull { property ->
                property.defaultValue?.let { TemplateDraftProperty(property.key, it, null) }
            },
        ),
        bindings = bindings,
        propertyContext = TemplatePropertyContext(
            input = PropertyInputContext(
                registry = state.index.propertyRegistry.typesByNormalizedKey.mapValues { it.value.wireName },
                members = roster?.let { household ->
                    household.choices.map { MemberPropertyChoice(it.name, it.choiceLabel(household), it.reference(household)) }
                }.orEmpty(),
                knownMemberReferences = roster?.let { household ->
                    household.members.map { it.reference(household) }
                }.orEmpty(),
                monthFirst = monthFirst,
            ),
            currentMemberReference = roster?.let { it.currentMember?.reference(it) },
        ),
    )
    val title = rendered.title.ifBlank { resolved.action.name.trim().ifEmpty { "New Note" } }
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = rendered.slug,
        initialMarkdown = rendered.markdown,
        displayTitle = title,
    )
}
