package io.f7z.spiti.plugin.pad

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

@Serializable
data class PadMessageDto(
    val id: String,
    val role: String,
    val author: String,
    val body: String,
    @SerialName("at_ms") val atMs: Long = 0L,
)

@Serializable
data class PadResolvedAnchorDto(
    val status: String,
    @SerialName("utf16_start") val utf16Start: Int? = null,
    @SerialName("utf16_end") val utf16End: Int? = null,
    val exact: String = "",
)

@Serializable
data class PadThreadDto(
    val id: String,
    val metadata: Map<String, JsonElement> = emptyMap(),
    @SerialName("created_at_ms") val createdAtMs: Long = 0L,
    @SerialName("resolved_anchor") val resolvedAnchor: PadResolvedAnchorDto,
    val messages: List<PadMessageDto> = emptyList(),
) {
    val isHighlight: Boolean get() = messages.isEmpty()
    val commentPrompt: String get() = if (isHighlight) "Comment…" else "Reply…"
    val commentAction: String get() = if (isHighlight) "Add Comment" else "Reply"

    fun formattedMetadata(): List<Pair<String, String>> =
        metadata.entries
            .sortedBy { it.key }
            .mapNotNull { (k, v) ->
                val label = (v as? JsonPrimitive)?.contentOrNull ?: v.toString()
                if (label.isBlank()) null else k to label
            }
}

@Serializable
data class PadListResponseDto(
    val threads: List<PadThreadDto> = emptyList(),
)

object PadWireJson {
    val codec = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    fun decodeThreads(payloadJson: String): List<PadThreadDto> =
        runCatching { codec.decodeFromString<PadListResponseDto>(payloadJson).threads }
            .getOrDefault(emptyList())
}
