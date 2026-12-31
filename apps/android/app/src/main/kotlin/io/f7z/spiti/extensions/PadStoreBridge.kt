package io.f7z.spiti.extensions

import io.f7z.spiti.plugin.pad.PadMessageDto
import io.f7z.spiti.plugin.pad.PadResolvedAnchorDto
import io.f7z.spiti.plugin.pad.PadStoreClient
import io.f7z.spiti.plugin.pad.PadThreadDto
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiPadThread
import uniffi.notes_peer.PadStore

/** Thin bridge adapting UniFFI `PadStore` to pure-Kotlin `PadStoreClient`. */
class PadStoreBridge(
    private val store: PadStore,
    private val revisionProvider: (String) -> Int,
) : PadStoreClient {
    override fun documentRevision(logicalPath: String): Int = revisionProvider(logicalPath)

    override suspend fun listThreads(
        logicalPath: String,
        author: String,
        role: String,
    ): List<PadThreadDto> = withContext(Dispatchers.IO) {
        store.listThreads(logicalPath, author, role).map(::mapThread)
    }

    override suspend fun createThread(
        logicalPath: String,
        utf16Start: Int,
        utf16End: Int,
        body: String?,
        author: String,
        role: String,
    ): String = withContext(Dispatchers.IO) {
        store.createThread(
            logicalPath = logicalPath,
            utf16Start = utf16Start.coerceAtLeast(0).toUInt(),
            utf16End = utf16End.coerceAtLeast(0).toUInt(),
            body = body,
            author = author,
            role = role,
        ).threadId
    }

    override suspend fun replyThread(
        logicalPath: String,
        threadId: String,
        body: String,
        author: String,
        role: String,
    ): PadThreadDto = withContext(Dispatchers.IO) {
        mapThread(store.replyThread(logicalPath, threadId, body, author, role))
    }

    override suspend fun deleteThread(
        logicalPath: String,
        threadId: String,
        author: String,
        role: String,
    ) = withContext(Dispatchers.IO) {
        store.deleteThread(logicalPath, threadId, author, role)
    }

    private fun mapThread(t: FfiPadThread): PadThreadDto = PadThreadDto(
        id = t.id,
        createdAtMs = t.createdAtMs,
        resolvedAnchor = PadResolvedAnchorDto(
            status = t.resolvedAnchor.status,
            utf16Start = t.resolvedAnchor.utf16Start?.toInt(),
            utf16End = t.resolvedAnchor.utf16End?.toInt(),
            exact = t.resolvedAnchor.exact,
        ),
        messages = t.messages.map { m ->
            PadMessageDto(
                id = m.id,
                role = m.role,
                author = m.author,
                body = m.body,
                atMs = m.atMs,
            )
        },
    )
}
