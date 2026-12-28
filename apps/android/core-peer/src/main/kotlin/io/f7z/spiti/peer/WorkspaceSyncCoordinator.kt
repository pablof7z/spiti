package io.f7z.spiti.peer

import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiPluginSyncDelta
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.PeerNotePresence
import uniffi.notes_peer.PeerPresence
import uniffi.notes_peer.PeerSyncSnapshot

/**
 * Mirrors iOS `WorkspaceSyncCoordinator` on Android:
 * - Binds foreground/background sync lifecycle to `ProcessLifecycleOwner`
 * - Runs all synchronous `LocalNotes` FFI calls on `Dispatchers.IO`
 * - Explicitly calls `interruptSyncWait()` / `interruptPresenceWait()` on cancellation
 * - Serializes `startSync()` / `startPresence()` against `pause()` via a `Mutex`
 */
class WorkspaceSyncCoordinator(
    private val notes: LocalNotes,
    private val onDataRevisionChanged: suspend () -> Unit,
    private val onCoverageRevisionChanged: suspend () -> Unit,
    private val onPluginDataChanged: suspend (FfiPluginSyncDelta) -> Unit = {},
) : DefaultLifecycleObserver {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lifecycleMutex = Mutex()

    private val _syncSnapshot = MutableStateFlow<PeerSyncSnapshot?>(null)
    val syncSnapshot: StateFlow<PeerSyncSnapshot?> = _syncSnapshot.asStateFlow()

    private val _collaborators = MutableStateFlow<List<PeerPresence>>(emptyList())
    val collaborators: StateFlow<List<PeerPresence>> = _collaborators.asStateFlow()

    private val _groupPresence = MutableStateFlow<List<PeerNotePresence>>(emptyList())
    val groupPresence: StateFlow<List<PeerNotePresence>> = _groupPresence.asStateFlow()

    private var syncLoopJob: Job? = null
    private var presenceLoopJob: Job? = null
    private var active = false

    fun attachToProcessLifecycle() {
        ProcessLifecycleOwner.get().lifecycle.addObserver(this)
    }

    fun detachFromProcessLifecycle() {
        ProcessLifecycleOwner.get().lifecycle.removeObserver(this)
    }

    override fun onStart(owner: LifecycleOwner) {
        scope.launch { setActive(true) }
    }

    override fun onStop(owner: LifecycleOwner) {
        scope.launch { setActive(false) }
    }

    suspend fun setActive(isActiveNow: Boolean) = withContext(Dispatchers.IO) {
        lifecycleMutex.withLock {
            if (active == isActiveNow) return@withLock
            if (isActiveNow) {
                try {
                    startLoopsLocked()
                    active = true
                } catch (failure: Exception) {
                    runCatching { notes.pause() }
                    throw failure
                }
            } else {
                active = false
                stopAndPauseLocked()
            }
        }
    }

    suspend fun nudgeSync() = withContext(Dispatchers.IO) {
        notes.nudgeSync()
    }

    suspend fun setOpenNote(
        path: String?,
        displayName: String,
        editing: Boolean,
        selectionStart: UInt? = null,
        selectionEnd: UInt? = null,
    ) = withContext(Dispatchers.IO) {
        notes.setOpenNote(path, displayName, editing, selectionStart, selectionEnd)
    }

    suspend fun updatePresenceSelection(start: UInt?, end: UInt?) = withContext(Dispatchers.IO) {
        notes.updatePresenceSelection(start, end)
    }

    suspend fun close() {
        withContext(Dispatchers.Main.immediate) { detachFromProcessLifecycle() }
        try {
            setActive(false)
        } finally {
            scope.cancel()
        }
    }

    private suspend fun startLoopsLocked() {
        notes.startSync()
        notes.startPresence()

        val initial = notes.syncSnapshot()
        _syncSnapshot.value = initial
        _collaborators.value = notes.collaborators()
        _groupPresence.value = runCatching { notes.groupPresence() }.getOrDefault(emptyList())

        val initialPluginDelta = runCatching { notes.drainPluginDataChanges() }.getOrNull()
        if (initialPluginDelta != null && hasPluginSyncChanges(initialPluginDelta)) {
            onPluginDataChanged(initialPluginDelta)
        }

        syncLoopJob = scope.launch {
            var afterRevision = initial.revision
            var lastDataRevision = initial.dataRevision
            var lastCoverageRevision = initial.coverageRevision
            var lastPluginDataRevision = initial.pluginDataRevision
            while (isActive) {
                try {
                    afterRevision = notes.waitForSyncChange(afterRevision)
                    val next = notes.syncSnapshot()
                    _syncSnapshot.value = next
                    if (next.dataRevision != lastDataRevision) {
                        lastDataRevision = next.dataRevision
                        lastCoverageRevision = next.coverageRevision
                        onDataRevisionChanged()
                    } else if (next.coverageRevision != lastCoverageRevision) {
                        lastCoverageRevision = next.coverageRevision
                        onCoverageRevisionChanged()
                    }
                    if (next.pluginDataRevision != lastPluginDataRevision) {
                        lastPluginDataRevision = next.pluginDataRevision
                        val pluginDelta = runCatching { notes.drainPluginDataChanges() }.getOrNull()
                        if (pluginDelta != null && hasPluginSyncChanges(pluginDelta)) {
                            onPluginDataChanged(pluginDelta)
                        }
                    }
                } catch (e: CancellationException) {
                    runCatching { notes.interruptSyncWait() }
                    throw e
                } catch (_: Throwable) {
                    if (!isActive) break
                }
            }
        }

        presenceLoopJob = scope.launch {
            var afterPresence = 0uL
            while (isActive) {
                try {
                    afterPresence = notes.waitForPresenceChange(afterPresence)
                    _collaborators.value = notes.collaborators()
                    _groupPresence.value = runCatching { notes.groupPresence() }.getOrDefault(emptyList())
                } catch (e: CancellationException) {
                    runCatching { notes.interruptPresenceWait() }
                    throw e
                } catch (_: Throwable) {
                    if (!isActive) break
                }
            }
        }
    }

    private suspend fun stopAndPauseLocked() {
        val sJob = syncLoopJob
        val pJob = presenceLoopJob
        syncLoopJob = null
        presenceLoopJob = null

        sJob?.cancel()
        pJob?.cancel()
        runCatching { notes.interruptSyncWait() }
        runCatching { notes.interruptPresenceWait() }
        sJob?.join()
        pJob?.join()
        runCatching { notes.pause() }
    }

    private fun hasPluginSyncChanges(delta: FfiPluginSyncDelta): Boolean =
        delta.fullRefresh || delta.changedNotes.isNotEmpty() || delta.updatedProperties.isNotEmpty()
}
