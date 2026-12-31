package io.f7z.spiti.plugin.pad

data class PadMessageDto(
    val id: String,
    val role: String,
    val author: String,
    val body: String,
    val atMs: Long = 0L,
)

data class PadResolvedAnchorDto(
    val status: String,
    val utf16Start: Int? = null,
    val utf16End: Int? = null,
    val exact: String = "",
)

data class PadThreadDto(
    val id: String,
    val metadata: Map<String, String> = emptyMap(),
    val createdAtMs: Long = 0L,
    val resolvedAnchor: PadResolvedAnchorDto,
    val messages: List<PadMessageDto> = emptyList(),
) {
    val isHighlight: Boolean get() = messages.isEmpty()
    val commentPrompt: String get() = if (isHighlight) "Comment…" else "Reply…"
    val commentAction: String get() = if (isHighlight) "Add Comment" else "Reply"

    fun formattedMetadata(): List<Pair<String, String>> =
        metadata.entries
            .sortedBy { it.key }
            .mapNotNull { (k, v) -> if (v.isBlank()) null else k to v }
}

/** Typed pure-Kotlin client interface backed by UniFFI `PadStore` at the app composition root. */
interface PadStoreClient {
    fun documentRevision(logicalPath: String): Int = 0
    suspend fun listThreads(logicalPath: String, author: String, role: String): List<PadThreadDto>
    suspend fun createThread(
        logicalPath: String,
        utf16Start: Int,
        utf16End: Int,
        body: String?,
        author: String,
        role: String,
    ): String
    suspend fun replyThread(
        logicalPath: String,
        threadId: String,
        body: String,
        author: String,
        role: String,
    ): PadThreadDto
    suspend fun deleteThread(
        logicalPath: String,
        threadId: String,
        author: String,
        role: String,
    )
}
