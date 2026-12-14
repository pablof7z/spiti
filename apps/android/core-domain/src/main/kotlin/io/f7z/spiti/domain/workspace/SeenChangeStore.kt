package io.f7z.spiti.domain.workspace

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

data class SeenNoteFingerprint(
    val noteId: String,
    val path: String,
    val remoteVersion: String,
    val contentHash: String
)

@Serializable
data class SeenEntry(
    val remoteVersion: String,
    val contentHash: String
)

@Serializable
data class SeenChangeSnapshot(
    val version: Int = CURRENT_VERSION,
    val bootstrapped: Boolean = false,
    val seenByNoteID: Map<String, SeenEntry> = emptyMap(),
    val carriedUnseenNoteIDs: Set<String> = emptySet()
) {
    companion object {
        const val CURRENT_VERSION = 1
    }
}

/**
 * Manages strictly local per-device, per-group seen watermarks persisted atomically
 * alongside `workspace.sqlite` in `<rootDirectory>/seen-versions.json`.
 */
class SeenChangeStore(private val rootDirectory: File? = null) {
    private val file: File? = rootDirectory?.let { File(it, "seen-versions.json") }
    var snapshot: SeenChangeSnapshot = file?.let(::load) ?: SeenChangeSnapshot()
        private set

    fun reconcile(
        notes: List<SeenNoteFingerprint>,
        isInitialSyncComplete: Boolean
    ): Set<String> {
        if (!snapshot.bootstrapped) {
            if (!isInitialSyncComplete) {
                return emptySet()
            }
            val initialMap = notes.associate { note ->
                note.noteId to SeenEntry(
                    remoteVersion = note.remoteVersion,
                    contentHash = note.contentHash
                )
            }
            val updated = SeenChangeSnapshot(
                version = SeenChangeSnapshot.CURRENT_VERSION,
                bootstrapped = true,
                seenByNoteID = initialMap,
                carriedUnseenNoteIDs = emptySet()
            )
            persistIfChanged(updated)
            return emptySet()
        }

        val activeIds = notes.mapTo(mutableSetOf()) { it.noteId }
        val mutableSeen = snapshot.seenByNoteID.toMutableMap()
        val mutableCarried = snapshot.carriedUnseenNoteIDs.toMutableSet()

        // Detect unchanged remote moves: a previously seen non-empty note disappeared from
        // the catalog while a brand-new note_id appeared with the exact same content_hash.
        val disappearedSeenHashCounts = mutableMapOf<String, Int>()
        for ((noteId, entry) in mutableSeen) {
            if (noteId !in activeIds &&
                noteId !in mutableCarried &&
                entry.contentHash.isNotEmpty() &&
                entry.contentHash != EMPTY_BLAKE3_HASH
            ) {
                disappearedSeenHashCounts[entry.contentHash] =
                    (disappearedSeenHashCounts[entry.contentHash] ?: 0) + 1
            }
        }

        for (note in notes) {
            if (note.noteId !in mutableSeen) {
                val remaining = disappearedSeenHashCounts[note.contentHash] ?: 0
                if (remaining > 0) {
                    disappearedSeenHashCounts[note.contentHash] = remaining - 1
                    mutableSeen[note.noteId] = SeenEntry(
                        remoteVersion = note.remoteVersion,
                        contentHash = note.contentHash
                    )
                }
            }
        }

        val prunedSeen = mutableSeen.filterKeys { it in activeIds }
        val prunedCarried = mutableCarried.intersect(activeIds)

        val updated = snapshot.copy(
            seenByNoteID = prunedSeen,
            carriedUnseenNoteIDs = prunedCarried
        )
        persistIfChanged(updated)
        return unseenPaths(notes)
    }

    fun unseenPaths(notes: List<SeenNoteFingerprint>): Set<String> {
        if (!snapshot.bootstrapped) return emptySet()
        val result = mutableSetOf<String>()
        for (note in notes) {
            if (isUnseen(note)) {
                result.add(note.path.lowercase())
            }
        }
        return result
    }

    fun isUnseen(note: SeenNoteFingerprint): Boolean {
        if (!snapshot.bootstrapped) return false
        if (note.noteId in snapshot.carriedUnseenNoteIDs) return true
        if (note.remoteVersion.isEmpty()) return false
        return snapshot.seenByNoteID[note.noteId]?.remoteVersion != note.remoteVersion
    }

    fun markSeen(notes: List<SeenNoteFingerprint>): Boolean {
        if (!snapshot.bootstrapped || notes.isEmpty()) return false
        val mutableSeen = snapshot.seenByNoteID.toMutableMap()
        val mutableCarried = snapshot.carriedUnseenNoteIDs.toMutableSet()
        for (note in notes) {
            mutableCarried.remove(note.noteId)
            mutableSeen[note.noteId] = SeenEntry(
                remoteVersion = note.remoteVersion,
                contentHash = note.contentHash
            )
        }
        return persistIfChanged(
            snapshot.copy(
                seenByNoteID = mutableSeen,
                carriedUnseenNoteIDs = mutableCarried
            )
        )
    }

    fun recordLocalMove(
        oldNoteId: String?,
        wasUnseen: Boolean,
        newNote: SeenNoteFingerprint
    ) {
        if (!snapshot.bootstrapped) return
        val mutableSeen = snapshot.seenByNoteID.toMutableMap()
        val mutableCarried = snapshot.carriedUnseenNoteIDs.toMutableSet()
        if (oldNoteId != null) {
            mutableSeen.remove(oldNoteId)
            mutableCarried.remove(oldNoteId)
        }
        if (wasUnseen) {
            mutableCarried.add(newNote.noteId)
        } else {
            mutableCarried.remove(newNote.noteId)
            mutableSeen[newNote.noteId] = SeenEntry(
                remoteVersion = newNote.remoteVersion,
                contentHash = newNote.contentHash
            )
        }
        persistIfChanged(
            snapshot.copy(
                seenByNoteID = mutableSeen,
                carriedUnseenNoteIDs = mutableCarried
            )
        )
    }

    private fun persistIfChanged(next: SeenChangeSnapshot): Boolean {
        if (next == snapshot) return false
        snapshot = next
        file?.let { save(next, it) }
        return true
    }

    companion object {
        const val EMPTY_BLAKE3_HASH = "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"

        private val json = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }

        private fun load(file: File): SeenChangeSnapshot {
            if (!file.exists()) return SeenChangeSnapshot()
            val decoded = runCatching {
                json.decodeFromString<SeenChangeSnapshot>(file.readText(Charsets.UTF_8))
            }.getOrNull() ?: return SeenChangeSnapshot()
            return if (decoded.version == SeenChangeSnapshot.CURRENT_VERSION) {
                decoded
            } else {
                SeenChangeSnapshot()
            }
        }

        private fun save(snapshot: SeenChangeSnapshot, file: File) {
            runCatching {
                file.parentFile?.mkdirs()
                val text = json.encodeToString(snapshot)
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(text, Charsets.UTF_8)
                if (!tmp.renameTo(file)) {
                    file.writeText(text, Charsets.UTF_8)
                    tmp.delete()
                }
            }
        }
    }
}
