package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.PluginActionResult
import io.f7z.spiti.pluginkit.PluginHostContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
enum class MosaicoQuestionKind {
    @SerialName("single_choice") SINGLE_CHOICE,
    @SerialName("multiple_choice") MULTIPLE_CHOICE,
    @SerialName("freeform") FREEFORM,
}

@Serializable
data class MosaicoQuestionOption(
    val id: String,
    val title: String,
    val description: String? = null,
)

@Serializable
data class MosaicoQuestion(
    val id: String,
    val kind: MosaicoQuestionKind = MosaicoQuestionKind.SINGLE_CHOICE,
    @SerialName("short_title") val shortTitle: String = "",
    val title: String,
    val description: String? = null,
    val options: List<MosaicoQuestionOption> = emptyList(),
) {
    val displayShortTitle: String get() = shortTitle.trim().ifEmpty { title }
}

@Serializable
data class MosaicoQuestionAnswer(
    @SerialName("question_id") val questionId: String,
    val values: List<String> = emptyList(),
)

@Serializable
data class MosaicoAnswerSummary(
    @SerialName("event_id") val eventId: String = "",
    val author: String = "",
    @SerialName("created_at") val createdAt: Long = 0L,
    val answers: List<MosaicoQuestionAnswer> = emptyList(),
)

@Serializable
data class MosaicoMessage(
    val id: String,
    val from: String = "",
    @SerialName("is_self") val isSelf: Boolean = false,
    val recipients: List<String> = emptyList(),
    val body: String = "",
    @SerialName("created_at") val createdAt: Long = 0L,
    val questions: List<MosaicoQuestion> = emptyList(),
    val answer: MosaicoAnswerSummary? = null,
)

@Serializable
data class MosaicoChannelPayload(
    val channel: String = "",
    val about: String = "",
    @SerialName("online_agents") val onlineAgents: List<MosaicoSessionSummary> = emptyList(),
    val messages: List<MosaicoMessage> = emptyList(),
)

@Serializable
data class MosaicoSessionPayload(
    val handle: String = "",
    val agent: String = "",
    val state: String = "",
    val title: String = "",
    val activity: String = "",
    val host: String = "",
    val messages: List<MosaicoMessage> = emptyList(),
)

@Serializable
data class MosaicoSessionSummary(
    val handle: String,
    val agent: String = "",
    val state: String = "",
    val title: String = "",
    val activity: String = "",
) {
    val displayName: String get() = title.ifBlank { "@${handle.trimStart('@')}" }
}

@Serializable
data class MosaicoPermanentAgent(
    val slug: String,
    val harness: String = "",
    @SerialName("use_criteria") val useCriteria: String = "",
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

@Serializable
data class MosaicoRosterPayload(
    val sessions: List<MosaicoSessionSummary> = emptyList(),
    @SerialName("permanent_agents") val permanentAgents: List<MosaicoPermanentAgent> = emptyList(),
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

@Serializable
private data class MosaicoSendMessage(val target: String, val message: String)

@Serializable
private data class MosaicoSubmitAnswers(
    @SerialName("question_event_id") val questionEventId: String,
    val answers: List<MosaicoQuestionAnswer>,
)

internal suspend fun PluginHostContext.sendMosaicoMessage(path: String, target: String, message: String): PluginActionResult =
    invokeVirtualAction(
        path, "send_to_session", MosaicoWireJson.codec.encodeToString(MosaicoSendMessage(target, message)),
    )

internal suspend fun PluginHostContext.answerMosaicoQuestion(
    path: String,
    questionEventId: String,
    answers: List<MosaicoQuestionAnswer>,
): PluginActionResult = invokeVirtualAction(
    path, "answer_question", MosaicoWireJson.codec.encodeToString(MosaicoSubmitAnswers(questionEventId, answers)),
)

@Serializable
data class MosaicoSessionPropertyState(
    @SerialName("unanswered_questions") val unansweredQuestions: Boolean? = null,
    @SerialName("unanswered_count") val unansweredCount: Int = 0,
    val complete: Boolean = false,
)

@Serializable
data class MosaicoSessionPropertiesSnapshot(
    val revision: String = "",
    val sessions: Map<String, MosaicoSessionPropertyState> = emptyMap(),
)

@Serializable
data class MosaicoWaitSessionPropertiesResponse(
    val changed: Boolean = false,
    val snapshot: MosaicoSessionPropertiesSnapshot = MosaicoSessionPropertiesSnapshot(),
)

object MosaicoWireJson {
    val codec = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    fun decodeChannel(bytes: ByteArray): MosaicoChannelPayload? =
        runCatching { codec.decodeFromString<MosaicoChannelPayload>(bytes.toString(Charsets.UTF_8)) }.getOrNull()

    fun decodeSession(bytes: ByteArray): MosaicoSessionPayload? =
        runCatching { codec.decodeFromString<MosaicoSessionPayload>(bytes.toString(Charsets.UTF_8)) }.getOrNull()

    fun decodeRoster(bytes: ByteArray): MosaicoRosterPayload? =
        runCatching { codec.decodeFromString<MosaicoRosterPayload>(bytes.toString(Charsets.UTF_8)) }.getOrNull()

    fun decodeSessionProperties(bytes: ByteArray): MosaicoSessionPropertiesSnapshot? =
        runCatching { codec.decodeFromString<MosaicoSessionPropertiesSnapshot>(bytes.toString(Charsets.UTF_8)) }.getOrNull()

    fun decodeWaitSessionProperties(bytes: ByteArray): MosaicoWaitSessionPropertiesResponse? =
        runCatching { codec.decodeFromString<MosaicoWaitSessionPropertiesResponse>(bytes.toString(Charsets.UTF_8)) }.getOrNull()
}
