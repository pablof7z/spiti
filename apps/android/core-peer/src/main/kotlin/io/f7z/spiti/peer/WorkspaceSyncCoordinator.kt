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
 * - Subscribes to sync, open-note presence, and group presence via push `StreamSubscription` flows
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
    private var groupPresenceLoopJob: Job? = null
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
        noteId: String?,
        displayName: String,
        editing: Boolean,
        selectionStart: UInt? = null,
        selectionEnd: UInt? = null,
    ) = withContext(Dispatchers.IO) {
        notes.setOpenNote(noteId, displayName, editing, selectionStart, selectionEnd)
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
            var lastDataRevision = initial.dataRevision
            var lastCoverageRevision = initial.coverageRevision
            var lastPluginDataRevision = initial.pluginDataRevision
            notesPeerRevisionFlow { observer ->
                notes.subscribeSyncChanges(observer)
            }.collect {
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
            }
        }

        presenceLoopJob = scope.launch {
            notesPeerRevisionFlow { observer ->
                notes.subscribePresenceChanges(observer)
            }.collect {
                _collaborators.value = notes.collaborators()
            }
        }

        groupPresenceLoopJob = scope.launch {
            notesPeerRevisionFlow { observer ->
                notes.subscribeGroupPresenceChanges(observer)
            }.collect {
                _groupPresence.value = runCatching { notes.groupPresence() }.getOrDefault(emptyList())
            }
        }
    }

    private suspend fun stopAndPauseLocked() {
        val sJob = syncLoopJob
        val pJob = presenceLoopJob
        val gpJob = groupPresenceLoopJob
        syncLoopJob = null
        presenceLoopJob = null
        groupPresenceLoopJob = null

        sJob?.cancel()
        pJob?.cancel()
        gpJob?.cancel()
        sJob?.join()
        pJob?.join()
        gpJob?.join()
        runCatching { notes.pause() }
    }

    private fun hasPluginSyncChanges(delta: FfiPluginSyncDelta): Boolean =
        delta.fullRefresh || delta.changedNotes.isNotEmpty() || delta.updatedProperties.isNotEmpty()
}
