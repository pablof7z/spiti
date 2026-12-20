package io.f7z.spiti.ui.commands

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.state.NewNoteDraft
import io.f7z.spiti.state.WorkspaceUiState
import uniffi.notes_peer.WorkspaceScopeLocation
import java.time.Instant
import java.time.ZoneId
import uniffi.notes_peer.TemplateBindings
import uniffi.notes_peer.TemplateDraftProperty
import uniffi.notes_peer.MemberPropertyChoice
import uniffi.notes_peer.PropertyInputContext
import uniffi.notes_peer.TemplatePropertyContext
import uniffi.notes_peer.TemplateDraftRequest
import uniffi.notes_peer.leadingMarkdownH1
import uniffi.notes_peer.quickActionFallbackName
import uniffi.notes_peer.renderTemplateDraft
import uniffi.notes_peer.templateAnchorTitle

private fun ResolvedQuickAction.canLaunchInWorkspace(): Boolean = action.templatePath == null

// Filter after scope resolution so an unsupported override still shadows its inherited action.
internal fun List<ResolvedQuickAction>.launchableInWorkspace(): List<ResolvedQuickAction> =
    filter { it.canLaunchInWorkspace() }

fun prepareQuickActionDraft(
    state: WorkspaceUiState,
    resolved: ResolvedQuickAction,
    anchor: WorkspaceScopeLocation,
): NewNoteDraft? {
    if (resolved.action.templatePath != null) return null
    val ownerTitle = anchor.ownerStoragePath?.let(state.notesMap::get)
        ?.let { leadingMarkdownH1(NoteDocument(it).body)?.text }
        ?.let { NoteDocument.cleanDisplayTitle(it) }
    val anchorTitle = templateAnchorTitle(anchor.leaf, ownerTitle, state.activeGroupName)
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
    val rendered = renderTemplateDraft(
        request = TemplateDraftRequest(
            template = null, inlineBody = resolved.action.bodyTemplate,
            titleOverride = null, actionTitle = resolved.action.defaultTitle,
            fallbackName = quickActionFallbackName(resolved.action.name),
            displayName = resolved.action.name,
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
                monthFirst = !NoteDocument.defaultPreferDayFirst(),
            ),
            currentMemberReference = roster?.let { it.currentMember?.reference(it) },
        ),
    )
    return NewNoteDraft(
        directory = resolved.targetDirectory,
        fallbackSlug = rendered.slug,
        initialMarkdown = rendered.markdown,
        displayTitle = rendered.displayTitle,
    )
}
