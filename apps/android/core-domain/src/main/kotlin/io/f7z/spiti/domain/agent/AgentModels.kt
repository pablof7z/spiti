package io.f7z.spiti.domain.agent

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.util.UUID

private open class FallbackEnumSerializer<T : Enum<T>>(
    serialName: String,
    private val fallback: T,
    private val encode: (T) -> String,
    private val decode: (String) -> T?,
) : KSerializer<T> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor(serialName, PrimitiveKind.STRING)

    override fun deserialize(decoder: Decoder): T {
        if (decoder is JsonDecoder) {
            val raw = (decoder.decodeJsonElement() as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?: return fallback
            return decode(raw) ?: fallback
        }
        return decode(decoder.decodeString()) ?: fallback
    }

    override fun serialize(encoder: Encoder, value: T) {
        encoder.encodeString(encode(value))
    }
}

private open class CoercingListSerializer<T>(
    private val elementSerializer: KSerializer<T>,
) : KSerializer<List<T>> {
    private val delegate = ListSerializer(elementSerializer)
    override val descriptor: SerialDescriptor = delegate.descriptor

    override fun deserialize(decoder: Decoder): List<T> {
        if (decoder is JsonDecoder) {
            val array = decoder.decodeJsonElement() as? JsonArray ?: return emptyList()
            return array.mapNotNull { item ->
                runCatching { decoder.json.decodeFromJsonElement(elementSerializer, item) }.getOrNull()
            }
        }
        return delegate.deserialize(decoder)
    }

    override fun serialize(encoder: Encoder, value: List<T>) {
        delegate.serialize(encoder, value)
    }
}

private object AgentSessionStatusSerializer : FallbackEnumSerializer<AgentSessionStatus>(
    serialName = "AgentSessionStatus",
    fallback = AgentSessionStatus.IDLE,
    encode = { it.rawValue },
    decode = { raw -> AgentSessionStatus.entries.firstOrNull { it.rawValue == raw } },
)

private object AgentTurnStatusSerializer : FallbackEnumSerializer<AgentTurnStatus>(
    serialName = "AgentTurnStatus",
    fallback = AgentTurnStatus.COMPLETED,
    encode = { it.rawValue },
    decode = { raw -> AgentTurnStatus.entries.firstOrNull { it.rawValue == raw } },
)

private object AgentActivityKindSerializer : FallbackEnumSerializer<AgentActivityItem.Kind>(
    serialName = "AgentActivityItem.Kind",
    fallback = AgentActivityItem.Kind.TOOL,
    encode = { it.rawValue },
    decode = { raw -> AgentActivityItem.Kind.entries.firstOrNull { it.rawValue == raw } },
)

private object AgentActivityStateSerializer : FallbackEnumSerializer<AgentActivityItem.State>(
    serialName = "AgentActivityItem.State",
    fallback = AgentActivityItem.State.RUNNING,
    encode = { it.rawValue },
    decode = { raw -> AgentActivityItem.State.entries.firstOrNull { it.rawValue == raw } },
)

private object CoercingStringListSerializer : CoercingListSerializer<String>(String.serializer())
private object CoercingActivityListSerializer : CoercingListSerializer<AgentActivityItem>(AgentActivityItem.serializer())

private object DefaultTimestampMsSerializer : KSerializer<Long> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("AgentTimestampMs", PrimitiveKind.LONG)

    override fun deserialize(decoder: Decoder): Long {
        if (decoder is JsonDecoder) {
            val prim = decoder.decodeJsonElement() as? JsonPrimitive
            return prim?.takeIf { !it.isString }?.longOrNull ?: System.currentTimeMillis()
        }
        return decoder.decodeLong()
    }

    override fun serialize(encoder: Encoder, value: Long) {
        encoder.encodeLong(value)
    }
}

@Serializable(with = AgentSessionStatusSerializer::class)
enum class AgentSessionStatus(val rawValue: String) {
    @SerialName("idle")
    IDLE("idle"),

    @SerialName("running")
    RUNNING("running"),

    @SerialName("error")
    ERROR("error"),

    @SerialName("archived")
    ARCHIVED("archived")
}

@Serializable(with = AgentTurnStatusSerializer::class)
enum class AgentTurnStatus(val rawValue: String) {
    @SerialName("queued")
    QUEUED("queued"),

    @SerialName("streaming")
    STREAMING("streaming"),

    @SerialName("completed")
    COMPLETED("completed"),

    @SerialName("stopped")
    STOPPED("stopped"),

    @SerialName("failed")
    FAILED("failed")
}

@Serializable
data class AgentSessionSummary(
    val id: String,
    @SerialName("group_id") val groupId: String,
    val title: String,
    val status: AgentSessionStatus = AgentSessionStatus.IDLE,
    @SerialName("last_message_preview") val lastMessagePreview: String? = null,
    @Serializable(with = CoercingStringListSerializer::class)
    @SerialName("source_channels") val sourceChannels: List<String> = emptyList(),
    @SerialName("created_at_ms") val createdAtMs: Long,
    @SerialName("updated_at_ms") val updatedAtMs: Long
)

@Serializable
data class AgentSessionsEnvelope(
    val sessions: List<AgentSessionSummary> = emptyList()
)

@Serializable
data class AgentCreateSessionRequest(
    val title: String? = null
)

@Serializable
data class AgentRenameSessionRequest(
    val title: String
)

@Serializable
data class AgentSendMessageRequest(
    @SerialName("client_message_id") val clientMessageId: String? = null,
    val text: String,
    @SerialName("streaming_behavior") val streamingBehavior: String? = null
)

@Serializable
data class AgentActivityItem(
    val id: String = UUID.randomUUID().toString(),
    val kind: Kind = Kind.TOOL,
    val label: String = "Working\u2026",
    @SerialName("note_path") val notePath: String? = null,
    val state: State = State.RUNNING
) {
    @Serializable(with = AgentActivityKindSerializer::class)
    enum class Kind(val rawValue: String) {
        @SerialName("thinking")
        THINKING("thinking"),

        @SerialName("webSearch")
        WEB_SEARCH("webSearch"),

        @SerialName("readingNote")
        READING_NOTE("readingNote"),

        @SerialName("editingNote")
        EDITING_NOTE("editingNote"),

        @SerialName("tool")
        TOOL("tool");

        companion object {
            fun fromRaw(raw: String?): Kind =
                entries.firstOrNull { it.rawValue == raw } ?: TOOL
        }
    }

    @Serializable(with = AgentActivityStateSerializer::class)
    enum class State(val rawValue: String) {
        @SerialName("running")
        RUNNING("running"),

        @SerialName("done")
        DONE("done"),

        @SerialName("error")
        ERROR("error");

        companion object {
            fun fromRaw(raw: String?): State =
                entries.firstOrNull { it.rawValue == raw } ?: RUNNING
        }
    }
}

@Serializable
data class AgentTranscriptItem(
    val id: String = UUID.randomUUID().toString(),
    @SerialName("turn_id") val turnId: String,
    val role: Role,
    val text: String,
    @Serializable(with = CoercingActivityListSerializer::class)
    val activities: List<AgentActivityItem> = emptyList(),
    @Serializable(with = CoercingStringListSerializer::class)
    @SerialName("edited_paths") val editedPaths: List<String> = emptyList(),
    val status: AgentTurnStatus = AgentTurnStatus.COMPLETED,
    @Serializable(with = DefaultTimestampMsSerializer::class)
    @SerialName("timestamp_ms") val timestampMs: Long = System.currentTimeMillis()
) {
    @Serializable
    enum class Role(val rawValue: String) {
        @SerialName("user")
        USER("user"),

        @SerialName("assistant")
        ASSISTANT("assistant")
    }
}

@Serializable
data class AgentServerStatus(
    @SerialName("group_id") val groupId: String,
    val available: Boolean,
    val paused: Boolean,
    @SerialName("member_id") val memberId: String,
    @SerialName("member_name") val memberName: String
)

@Serializable
data class AgentSessionDetail(
    val session: AgentSessionSummary,
    val transcript: List<AgentTranscriptItem> = emptyList(),
    @SerialName("last_event_seq") val lastEventSeq: Int = 0
)

@Serializable
data class AgentSendResult(
    @SerialName("turn_id") val turnId: String,
    val status: AgentTurnStatus,
    @SerialName("session_id") val sessionId: String,
    val deduplicated: Boolean
)

@Serializable
data class AgentStopResult(
    @SerialName("turn_id") val turnId: String? = null,
    val status: String
)

sealed class AgentStreamEvent {
    abstract val seq: Int
    abstract val turnId: String

    data class TurnStarted(
        override val seq: Int,
        override val turnId: String
    ) : AgentStreamEvent()

    data class TextDelta(
        override val seq: Int,
        override val turnId: String,
        val delta: String
    ) : AgentStreamEvent()

    data class Activity(
        override val seq: Int,
        override val turnId: String,
        val item: AgentActivityItem
    ) : AgentStreamEvent()

    data class NoteLink(
        override val seq: Int,
        override val turnId: String,
        val path: String,
        val action: String
    ) : AgentStreamEvent()

    data class TurnCompleted(
        override val seq: Int,
        override val turnId: String,
        val title: String?,
        val editedPaths: List<String>
    ) : AgentStreamEvent()

    data class TurnStopped(
        override val seq: Int,
        override val turnId: String
    ) : AgentStreamEvent()

    data class TurnFailed(
        override val seq: Int,
        override val turnId: String,
        val errorCode: String,
        val message: String
    ) : AgentStreamEvent()
}

sealed class AgentClientError(val userMessage: String) : Exception(userMessage) {
    data object Unconfigured : AgentClientError("No household agent is connected for this workspace.")
    data object Paused : AgentClientError("The household agent is paused. Ask an operator to resume it.")
    data object Unauthorized : AgentClientError("This device isn\u2019t authorized for the household agent.")
    data object GroupNotConfigured : AgentClientError("This group doesn\u2019t have a household agent yet.")
    data class Offline(val detail: String) : AgentClientError(
        detail.ifEmpty { "Unable to reach the household agent." }
    )
    data class ServerError(val statusCode: Int, val detail: String) : AgentClientError(
        detail.ifEmpty { "The household agent couldn\u2019t complete that request." }
    )
}

@Serializable
data class AgentCachePayload(
    val groupID: String,
    val sessions: List<AgentSessionSummary> = emptyList(),
    val transcripts: Map<String, List<AgentTranscriptItem>> = emptyMap()
)
