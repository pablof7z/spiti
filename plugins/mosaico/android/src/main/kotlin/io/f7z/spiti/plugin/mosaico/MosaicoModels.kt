package io.f7z.spiti.plugin.mosaico

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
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
    @SerialName("group_id") val groupId: String = "",
    val messages: List<MosaicoMessage> = emptyList(),
    val cursor: String? = null,
)

@Serializable
data class MosaicoSessionPayload(
    @SerialName("session_id") val sessionId: String = "",
    val handle: String = "",
    val name: String = "",
    val state: String = "",
    val status: String? = null,
    val branch: String? = null,
    val workspace: String? = null,
    val host: String? = null,
    val messages: List<MosaicoMessage> = emptyList(),
    val cursor: String? = null,
)

@Serializable
data class MosaicoRosterMember(
    val id: String = "",
    val handle: String = "",
    @SerialName("display_name") val displayName: String = "",
    val kind: String = "agent",
    val state: String? = null,
    val status: String? = null,
)

@Serializable
data class MosaicoRosterPayload(
    val members: List<MosaicoRosterMember> = emptyList(),
    val agents: List<MosaicoRosterMember> = emptyList(),
) {
    fun allEntries(): List<MosaicoRosterMember> =
        if (members.isNotEmpty()) members else agents
}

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
