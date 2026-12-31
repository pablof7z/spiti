package io.f7z.spiti.extensions

import io.f7z.spiti.peer.notesPeerRevisionFlow
import io.f7z.spiti.plugin.mosaico.MosaicoAnswerSummary
import io.f7z.spiti.plugin.mosaico.MosaicoBackendClient
import io.f7z.spiti.plugin.mosaico.MosaicoCatalog
import io.f7z.spiti.plugin.mosaico.MosaicoCatalogChannel
import io.f7z.spiti.plugin.mosaico.MosaicoChannelPayload
import io.f7z.spiti.plugin.mosaico.MosaicoMessage
import io.f7z.spiti.plugin.mosaico.MosaicoMountDraft
import io.f7z.spiti.plugin.mosaico.MosaicoMountFilterEdit
import io.f7z.spiti.plugin.mosaico.MosaicoMountFilterRow
import io.f7z.spiti.plugin.mosaico.MosaicoMountFilterState
import io.f7z.spiti.plugin.mosaico.MosaicoMountFiltersInput
import io.f7z.spiti.plugin.mosaico.MosaicoPermanentAgent
import io.f7z.spiti.plugin.mosaico.MosaicoQuestion
import io.f7z.spiti.plugin.mosaico.MosaicoQuestionAnswer
import io.f7z.spiti.plugin.mosaico.MosaicoQuestionKind
import io.f7z.spiti.plugin.mosaico.MosaicoQuestionOption
import io.f7z.spiti.plugin.mosaico.MosaicoRosterPayload
import io.f7z.spiti.plugin.mosaico.MosaicoSessionPayload
import io.f7z.spiti.plugin.mosaico.MosaicoSessionPropertiesDelta
import io.f7z.spiti.plugin.mosaico.MosaicoSessionPropertyState
import io.f7z.spiti.plugin.mosaico.MosaicoSessionSummary
import io.f7z.spiti.extensionpoints.PluginMountBinding
import io.f7z.spiti.extensionpoints.PluginTransportException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiMosaicoCatalog
import uniffi.notes_peer.FfiMosaicoCatalogChannel
import uniffi.notes_peer.FfiMosaicoChannelPayload
import uniffi.notes_peer.FfiMosaicoMessage
import uniffi.notes_peer.FfiMosaicoMountDraft
import uniffi.notes_peer.FfiMosaicoMountFilterEdit
import uniffi.notes_peer.FfiMosaicoMountFilterSelections
import uniffi.notes_peer.FfiMosaicoMountFilters
import uniffi.notes_peer.FfiMosaicoQuestionAnswer
import uniffi.notes_peer.FfiMosaicoRosterPayload
import uniffi.notes_peer.FfiMosaicoSessionPayload
import uniffi.notes_peer.FfiMosaicoSessionSummary
import uniffi.notes_peer.FfiPluginException
import uniffi.notes_peer.MosaicoClient
import uniffi.notes_peer.MosaicoException

/** Thin bridge adapting UniFFI `MosaicoClient` to pure-Kotlin `MosaicoBackendClient`. */
class MosaicoClientBridge(
    private val client: MosaicoClient,
) : MosaicoBackendClient {
    override fun updateLocalConfig(relay: String?, nsec: String?) {
        try {
            client.updateLocalConfig(relay, nsec)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun loadCatalog(relay: String?): MosaicoCatalog = withContext(Dispatchers.IO) {
        try {
            val ffi = client.loadCatalog(relay)
            MosaicoCatalog(
                workspaces = ffi.workspaces,
                channels = ffi.channels.map { MosaicoCatalogChannel(it.path, it.workspace, it.about) },
            )
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun editMountFilters(
        filters: MosaicoMountFiltersInput,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit?,
    ): MosaicoMountFilterState = withContext(Dispatchers.IO) {
        try {
            val ffi = client.editMountFilters(
                filters = FfiMosaicoMountFilters(
                    workspace = filters.workspace,
                    includeWorkspaces = filters.includeWorkspaces,
                    excludeWorkspaces = filters.excludeWorkspaces,
                    includeChannels = filters.includeChannels,
                    excludeChannels = filters.excludeChannels,
                ),
                catalog = FfiMosaicoCatalog(
                    workspaces = catalog.workspaces,
                    channels = catalog.channels.map { FfiMosaicoCatalogChannel(it.path, it.workspace, it.about) },
                ),
                edit = edit?.let { FfiMosaicoMountFilterEdit(it.filter, it.value) },
            )
            MosaicoMountFilterState(
                selections = mapOf(
                    "include_workspaces" to ffi.selections.includeWorkspaces,
                    "exclude_workspaces" to ffi.selections.excludeWorkspaces,
                    "include_channels" to ffi.selections.includeChannels,
                    "exclude_channels" to ffi.selections.excludeChannels,
                ),
                rows = ffi.rows.mapValues { (_, items) ->
                    items.map {
                        MosaicoMountFilterRow(
                            id = it.id,
                            value = it.value,
                            description = it.description,
                            selected = it.selected,
                            available = it.available,
                        )
                    }
                },
            )
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun saveMountOptions(
        expectedGroupId: String,
        original: PluginMountBinding?,
        path: String?,
        draft: MosaicoMountDraft,
    ): PluginMountBinding = withContext(Dispatchers.IO) {
        try {
            val saved = client.saveMountOptions(
                expectedGroupId = expectedGroupId,
                original = original?.let {
                    FfiMountBinding(
                        id = it.id,
                        mountPath = it.mountPath,
                        pattern = it.pattern,
                        pluginId = it.pluginId,
                        optionsJson = it.optionsJson,
                        sourceToken = it.sourceToken,
                    )
                },
                path = path,
                draft = FfiMosaicoMountDraft(
                    view = draft.view.wireName,
                    includeStoppedSessions = draft.includeStopped,
                    selections = FfiMosaicoMountFilterSelections(
                        includeWorkspaces = draft.selections["include_workspaces"].orEmpty(),
                        excludeWorkspaces = draft.selections["exclude_workspaces"].orEmpty(),
                        includeChannels = draft.selections["include_channels"].orEmpty(),
                        excludeChannels = draft.selections["exclude_channels"].orEmpty(),
                    ),
                ),
            )
            PluginMountBinding(
                id = saved.id,
                pluginId = saved.pluginId,
                mountPath = saved.mountPath,
                pattern = saved.pattern,
                optionsJson = saved.optionsJson,
                sourceToken = saved.sourceToken,
            )
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun readRoster(logicalPath: String): MosaicoRosterPayload = withContext(Dispatchers.IO) {
        try {
            mapRoster(client.readRoster(logicalPath))
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun readSession(logicalPath: String): MosaicoSessionPayload = withContext(Dispatchers.IO) {
        try {
            mapSession(client.readSession(logicalPath).payload)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun readChannelMounted(logicalPath: String): MosaicoChannelPayload = withContext(Dispatchers.IO) {
        try {
            mapChannel(client.readChannelMounted(logicalPath).payload)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun sendSessionReply(
        logicalPath: String,
        target: String,
        message: String,
    ): MosaicoSessionPayload? = withContext(Dispatchers.IO) {
        try {
            client.sendSessionReply(logicalPath, target, message).updated?.let(::mapSession)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun answerSessionQuestion(
        logicalPath: String,
        questionEventId: String,
        answers: List<MosaicoQuestionAnswer>,
    ): MosaicoSessionPayload? = withContext(Dispatchers.IO) {
        try {
            client.answerSessionQuestion(
                logicalPath,
                questionEventId,
                answers.map { FfiMosaicoQuestionAnswer(it.questionId, it.values) },
            ).updated?.let(::mapSession)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun sendChannelReplyMounted(
        logicalPath: String,
        target: String,
        message: String,
    ): MosaicoChannelPayload? = withContext(Dispatchers.IO) {
        try {
            client.sendChannelReplyMounted(logicalPath, target, message).updated?.let(::mapChannel)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun answerChannelQuestionMounted(
        logicalPath: String,
        questionEventId: String,
        answers: List<MosaicoQuestionAnswer>,
    ): MosaicoChannelPayload? = withContext(Dispatchers.IO) {
        try {
            client.answerChannelQuestionMounted(
                logicalPath,
                questionEventId,
                answers.map { FfiMosaicoQuestionAnswer(it.questionId, it.values) },
            ).updated?.let(::mapChannel)
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override suspend fun sessionPropertiesDelta(
        handles: List<String>,
        sinceRevision: Long,
        relay: String?,
    ): MosaicoSessionPropertiesDelta = withContext(Dispatchers.IO) {
        try {
            val delta = client.sessionPropertiesDelta(
                handles = handles,
                sinceRevision = sinceRevision.coerceAtLeast(0L).toULong(),
                relay = relay,
            )
            MosaicoSessionPropertiesDelta(
                revision = delta.revision.toLong(),
                fullSnapshot = delta.fullSnapshot,
                changed = delta.changed.mapValues { (_, st) ->
                    MosaicoSessionPropertyState(
                        unansweredQuestions = st.unansweredQuestions,
                        unansweredCount = st.unansweredCount.toInt(),
                        complete = st.complete,
                    )
                },
            )
        } catch (error: Throwable) {
            throw translate(error)
        }
    }

    override fun subscribeRoster(): Flow<ULong> = notesPeerRevisionFlow { observer ->
        client.subscribeRoster(observer)
    }.catch { error -> throw translate(error) }

    override fun subscribeVirtualPath(logicalPath: String): Flow<ULong> = notesPeerRevisionFlow { observer ->
        client.subscribeVirtualPath(logicalPath, observer)
    }.catch { error -> throw translate(error) }

    private fun mapSessionSummary(s: FfiMosaicoSessionSummary) = MosaicoSessionSummary(
        handle = s.handle,
        agent = s.agent,
        state = s.state,
        title = s.title,
        activity = s.activity,
    )

    private fun mapMessage(m: FfiMosaicoMessage) = MosaicoMessage(
        id = m.id,
        from = m.from,
        isSelf = m.isSelf,
        recipients = m.recipients,
        body = m.body,
        createdAt = m.createdAt.toLong(),
        questions = m.questions.map { q ->
            MosaicoQuestion(
                id = q.id,
                kind = when (q.kind.lowercase()) {
                    "multiple_choice" -> MosaicoQuestionKind.MULTIPLE_CHOICE
                    "freeform" -> MosaicoQuestionKind.FREEFORM
                    else -> MosaicoQuestionKind.SINGLE_CHOICE
                },
                shortTitle = q.shortTitle,
                title = q.title,
                description = q.description,
                options = q.options.map { MosaicoQuestionOption(it.id, it.title, it.description) },
            )
        },
        answer = m.answer?.let { a ->
            MosaicoAnswerSummary(
                eventId = a.eventId,
                author = a.author,
                createdAt = a.createdAt.toLong(),
                answers = a.answers.map { MosaicoQuestionAnswer(it.questionId, it.values) },
            )
        },
    )

    private fun mapChannel(c: FfiMosaicoChannelPayload) = MosaicoChannelPayload(
        channel = c.channel,
        about = c.about,
        onlineAgents = c.onlineAgents.map(::mapSessionSummary),
        messages = c.messages.map(::mapMessage),
    )

    private fun mapSession(s: FfiMosaicoSessionPayload) = MosaicoSessionPayload(
        handle = s.handle,
        agent = s.agent,
        state = s.state,
        title = s.title,
        activity = s.activity,
        host = s.host,
        messages = s.messages.map(::mapMessage),
    )

    private fun mapRoster(r: FfiMosaicoRosterPayload) = MosaicoRosterPayload(
        sessions = r.sessions.map(::mapSessionSummary),
        permanentAgents = r.permanentAgents.map {
            MosaicoPermanentAgent(it.slug, it.harness, it.useCriteria, it.description.orEmpty())
        },
    )

    private fun translate(error: Throwable): Throwable = when (error) {
        is PluginTransportException -> error
        is MosaicoException.NotFound -> PluginTransportException.Unavailable(error.detail, error)
        is MosaicoException.Conflict -> PluginTransportException.ProviderFailure(error.detail, error)
        is MosaicoException.InvalidConfig -> PluginTransportException.ProviderFailure(error.detail, error)
        is MosaicoException.InvalidInput -> PluginTransportException.ProviderFailure(error.detail, error)
        is MosaicoException.ProviderFailure -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginException.NotFound -> PluginTransportException.Unavailable(error.detail, error)
        is FfiPluginException.Conflict -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginException.CapabilityDenied -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginException.InvalidConfig -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginException.InvalidAction -> PluginTransportException.ProviderFailure(error.detail, error)
        is FfiPluginException.ProviderFailure -> PluginTransportException.ProviderFailure(error.detail, error)
        else -> error
    }
}
