package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.extensionpoints.PluginMountBinding
import kotlinx.coroutines.flow.Flow

enum class MosaicoQuestionKind {
    SINGLE_CHOICE,
    MULTIPLE_CHOICE,
    FREEFORM,
}

data class MosaicoQuestionOption(
    val id: String,
    val title: String,
    val description: String? = null,
)

data class MosaicoQuestion(
    val id: String,
    val kind: MosaicoQuestionKind = MosaicoQuestionKind.SINGLE_CHOICE,
    val shortTitle: String = "",
    val title: String,
    val description: String? = null,
    val options: List<MosaicoQuestionOption> = emptyList(),
) {
    val displayShortTitle: String get() = shortTitle.trim().ifEmpty { title }
}

data class MosaicoQuestionAnswer(
    val questionId: String,
    val values: List<String> = emptyList(),
)

data class MosaicoAnswerSummary(
    val eventId: String = "",
    val author: String = "",
    val createdAt: Long = 0L,
    val answers: List<MosaicoQuestionAnswer> = emptyList(),
)

data class MosaicoMessage(
    val id: String,
    val from: String = "",
    val isSelf: Boolean = false,
    val recipients: List<String> = emptyList(),
    val body: String = "",
    val createdAt: Long = 0L,
    val questions: List<MosaicoQuestion> = emptyList(),
    val answer: MosaicoAnswerSummary? = null,
)

data class MosaicoChannelPayload(
    val channel: String = "",
    val about: String = "",
    val onlineAgents: List<MosaicoSessionSummary> = emptyList(),
    val messages: List<MosaicoMessage> = emptyList(),
)

data class MosaicoSessionPayload(
    val handle: String = "",
    val agent: String = "",
    val state: String = "",
    val title: String = "",
    val activity: String = "",
    val host: String = "",
    val messages: List<MosaicoMessage> = emptyList(),
)

data class MosaicoSessionSummary(
    val handle: String,
    val agent: String = "",
    val state: String = "",
    val title: String = "",
    val activity: String = "",
) {
    val displayName: String get() = title.ifBlank { "@${handle.trimStart('@')}" }
}

data class MosaicoPermanentAgent(
    val slug: String,
    val harness: String = "",
    val useCriteria: String = "",
    val description: String = "",
)

data class MosaicoRosterMember(
    val id: String,
    val handle: String,
    val displayName: String,
    val isPermanent: Boolean = false,
    val state: String = "",
    val status: String = "",
)

data class MosaicoRosterPayload(
    val sessions: List<MosaicoSessionSummary> = emptyList(),
    val permanentAgents: List<MosaicoPermanentAgent> = emptyList(),
) {
    fun allEntries(): List<MosaicoRosterMember> = sessions.map {
        MosaicoRosterMember(
            id = it.handle,
            handle = it.handle,
            displayName = it.displayName,
            state = it.state,
            status = it.activity,
        )
    } + permanentAgents.map {
        MosaicoRosterMember(
            id = "${it.slug}:${it.harness}",
            handle = it.slug,
            displayName = "@${it.slug.trimStart('@')}",
            isPermanent = true,
            status = it.description.ifBlank { it.useCriteria },
        )
    }
}

data class MosaicoSessionPropertyState(
    val unansweredQuestions: Boolean? = null,
    val unansweredCount: Int = 0,
    val complete: Boolean = false,
)

data class MosaicoSessionPropertiesDelta(
    val revision: Long = 0L,
    val fullSnapshot: Boolean = false,
    val changed: Map<String, MosaicoSessionPropertyState> = emptyMap(),
)

data class MosaicoCatalogChannel(
    val path: String,
    val workspace: String,
    val about: String = "",
)

data class MosaicoCatalog(
    val workspaces: List<String> = emptyList(),
    val channels: List<MosaicoCatalogChannel> = emptyList(),
)

data class MosaicoMountFiltersInput(
    val workspace: String? = null,
    val includeWorkspaces: List<String> = emptyList(),
    val excludeWorkspaces: List<String> = emptyList(),
    val includeChannels: List<String> = emptyList(),
    val excludeChannels: List<String> = emptyList(),
)

data class MosaicoMountFilterEdit(val filter: String, val value: String)

data class MosaicoMountFilterRow(
    val id: String,
    val value: String,
    val description: String,
    val selected: Boolean,
    val available: Boolean,
)

data class MosaicoMountFilterState(
    val selections: Map<String, List<String>>,
    val rows: Map<String, List<MosaicoMountFilterRow>>,
) {
    fun filterInput(): MosaicoMountFiltersInput = MosaicoMountFiltersInput(
        includeWorkspaces = selections["include_workspaces"].orEmpty(),
        excludeWorkspaces = selections["exclude_workspaces"].orEmpty(),
        includeChannels = selections["include_channels"].orEmpty(),
        excludeChannels = selections["exclude_channels"].orEmpty(),
    )
}

enum class MosaicoMountView(val wireName: String, val title: String) {
    ALL("all", "Channels and sessions"),
    CHANNELS("channels", "Channels"),
    SESSIONS("sessions", "Sessions"),
}

data class MosaicoMountDraft(
    val view: MosaicoMountView = MosaicoMountView.ALL,
    val includeStopped: Boolean = false,
    val selections: Map<String, List<String>> = emptyMap(),
) {
    internal operator fun get(filter: MosaicoMountFilter): List<String> = selections[filter.key].orEmpty()
}

/** Typed pure-Kotlin backend client backed by UniFFI `MosaicoClient` at the app composition root. */
interface MosaicoBackendClient {
    fun updateLocalConfig(relay: String?, nsec: String?)
    suspend fun loadCatalog(relay: String?): MosaicoCatalog
    suspend fun editMountFilters(
        filters: MosaicoMountFiltersInput,
        catalog: MosaicoCatalog,
        edit: MosaicoMountFilterEdit? = null,
    ): MosaicoMountFilterState
    suspend fun saveMountOptions(
        expectedGroupId: String,
        original: PluginMountBinding?,
        path: String?,
        draft: MosaicoMountDraft,
    ): PluginMountBinding
    suspend fun readRoster(logicalPath: String): MosaicoRosterPayload
    suspend fun readSession(logicalPath: String): MosaicoSessionPayload
    suspend fun readChannelMounted(logicalPath: String): MosaicoChannelPayload
    suspend fun sendSessionReply(logicalPath: String, target: String, message: String): MosaicoSessionPayload?
    suspend fun answerSessionQuestion(
        logicalPath: String,
        questionEventId: String,
        answers: List<MosaicoQuestionAnswer>,
    ): MosaicoSessionPayload?
    suspend fun sendChannelReplyMounted(logicalPath: String, target: String, message: String): MosaicoChannelPayload?
    suspend fun answerChannelQuestionMounted(
        logicalPath: String,
        questionEventId: String,
        answers: List<MosaicoQuestionAnswer>,
    ): MosaicoChannelPayload?
    suspend fun sessionPropertiesDelta(
        handles: List<String>,
        sinceRevision: Long,
        relay: String? = null,
    ): MosaicoSessionPropertiesDelta
    fun subscribeRoster(): Flow<ULong>
    fun subscribeVirtualPath(logicalPath: String): Flow<ULong>
}
