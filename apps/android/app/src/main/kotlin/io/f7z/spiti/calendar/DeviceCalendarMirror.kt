package io.f7z.spiti.calendar

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import io.f7z.spiti.domain.views.SavedView
import io.f7z.spiti.domain.views.SavedViewDocument
import io.f7z.spiti.domain.views.SavedViewEvaluator
import io.f7z.spiti.domain.views.SavedViewPresentation
import io.f7z.spiti.domain.views.toCalendarMirrorEvent
import io.f7z.spiti.state.SyncStatus
import io.f7z.spiti.state.WorkspaceUiState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

data class CalendarMirrorKey(val groupId: String, val viewId: String) {
    internal val encoded: String get() = "$groupId\n$viewId"
}

enum class CalendarMirrorMode { ENABLED, PAUSED, REMOVE_PENDING }

data class CalendarMirrorStatus(
    val mode: CalendarMirrorMode,
    val message: String? = null,
)

class DeviceCalendarMirror(
    private val context: Context,
    private val workspace: StateFlow<WorkspaceUiState>,
) : DefaultLifecycleObserver {
    private val preferences = context.getSharedPreferences("calendar-mirrors", Context.MODE_PRIVATE)
    private val provider = DeviceCalendarProvider(context)
    private val mutex = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val saved = preferences.all.mapNotNull { (encoded, value) ->
        val separator = encoded.indexOf('\n')
        val mode = CalendarMirrorMode.entries.firstOrNull { it.name == value }
        if (separator <= 0 || mode == null) null
        else CalendarMirrorKey(encoded.substring(0, separator), encoded.substring(separator + 1)) to CalendarMirrorStatus(mode)
    }.toMap()
    private val _statuses = MutableStateFlow(saved)
    val statuses: StateFlow<Map<CalendarMirrorKey, CalendarMirrorStatus>> = _statuses.asStateFlow()

    init {
        ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        scope.launch {
            var previous: WorkspaceUiState? = null
            workspace.collect { state ->
                if (previous?.let { sameCalendarInputs(it, state) } != true) {
                    previous = state
                    refresh()
                }
            }
        }
    }

    override fun onStart(owner: LifecycleOwner) {
        scope.launch { refresh() }
    }

    fun hasPermissions(): Boolean = REQUIRED_PERMISSIONS.all {
        ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
    }

    suspend fun enable(key: CalendarMirrorKey) = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (!hasPermissions()) return@withLock
            val state = workspace.value
            if (state.activeGroupId != key.groupId || state.syncStatus == SyncStatus.APPROVAL_REQUIRED) return@withLock
            val definition = definition(key, state) ?: return@withLock
            if (definition.viewAs != SavedViewPresentation.CALENDAR) return@withLock
            if (saveMode(key, CalendarMirrorMode.ENABLED)) reconcile(key, state)
        }
    }

    suspend fun pause(key: CalendarMirrorKey) = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (_statuses.value[key]?.mode == CalendarMirrorMode.ENABLED) saveMode(key, CalendarMirrorMode.PAUSED)
        }
    }

    suspend fun remove(key: CalendarMirrorKey) = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (key in _statuses.value) {
                if (saveMode(key, CalendarMirrorMode.REMOVE_PENDING)) removePending(key)
            }
        }
    }

    private suspend fun refresh() = mutex.withLock {
        val state = workspace.value
        if (!state.isInitialized) return@withLock
        val groups = state.joinedGroups.mapTo(HashSet()) { it.id }
        for ((key, status) in _statuses.value) {
            when {
                status.mode == CalendarMirrorMode.REMOVE_PENDING -> removePending(key)
                key.groupId !in groups && key.groupId != state.activeGroupId -> {
                    if (saveMode(key, CalendarMirrorMode.REMOVE_PENDING)) removePending(key)
                }
                key.groupId != state.activeGroupId -> Unit
                state.syncStatus == SyncStatus.APPROVAL_REQUIRED -> {
                    if (saveMode(key, CalendarMirrorMode.REMOVE_PENDING)) removePending(key)
                }
                status.mode == CalendarMirrorMode.ENABLED -> reconcile(key, state)
            }
        }
    }

    private fun reconcile(key: CalendarMirrorKey, state: WorkspaceUiState) {
        val definition = definition(key, state)
        if (definition == null) {
            // The first loaded peer snapshot can still be partial.
            if (state.syncStatus == SyncStatus.SYNCED) {
                if (saveMode(key, CalendarMirrorMode.REMOVE_PENDING)) removePending(key)
            }
            return
        }
        try {
            val view = resolve(key, state, definition)
            if (view == null) {
                setMessage(key, "The base view is unavailable. The calendar has kept its last events.")
                return
            }
            if (view.viewAs != SavedViewPresentation.CALENDAR) {
                if (saveMode(key, CalendarMirrorMode.REMOVE_PENDING)) removePending(key)
                return
            }
            if (!hasPermissions()) {
                setMessage(key, "Allow Calendar access to update this mirror.")
                return
            }
            val roster = state.roster
            val member = roster?.currentMember
            val items = SavedViewEvaluator.evaluate(
                view = view,
                context = SavedViewEvaluator.Context(
                    index = state.index,
                    textForPath = { state.notesMap[it].orEmpty() },
                    currentMemberId = roster?.currentMemberId,
                    currentMemberNames = setOfNotNull(member?.name, member?.let { roster?.let(it::choiceLabel) }),
                ),
            ).calendarItems
            provider.reconcile(key, "Spiti+ · ${state.resolvedGroupTitle} · ${view.title}", items.map {
                it.toCalendarMirrorEvent(key.groupId)
            })
            setMessage(key, null)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            setMessage(key, "Couldn't update the device calendar. Try again.")
        }
    }

    private fun definition(key: CalendarMirrorKey, state: WorkspaceUiState): SavedView? {
        val overlay = attachment(key, state)
        if (overlay != null) {
            val inherited = SavedViewDocument.resolve(overlay, key.viewId.substringBeforeLast("#view:"), state::viewDefinition)
            return inherited.resolvedView ?: SavedView(id = key.viewId, title = overlay.displayName, viewAs = SavedViewPresentation.CALENDAR)
        }
        return state.allSavedViews.firstOrNull { it.id == key.viewId }
    }

    private fun resolve(key: CalendarMirrorKey, state: WorkspaceUiState, definition: SavedView): SavedView? {
        val overlay = attachment(key, state)
        return if (overlay != null) {
            SavedViewDocument.resolve(overlay, key.viewId.substringBeforeLast("#view:"), state::viewDefinition).resolvedView
        } else {
            SavedViewDocument.resolve(definition, state::viewDefinition).resolvedView
        }
    }

    private fun attachment(key: CalendarMirrorKey, state: WorkspaceUiState) =
        key.viewId.substringBeforeLast("#view:", "").takeIf { it.isNotBlank() }
            ?.let(state.notesMap::get)
            ?.let(SavedViewDocument::attachedViews)
            ?.firstOrNull { it.id == key.viewId.substringAfterLast("#view:").let { id -> "overlay:$id" } }

    private fun removePending(key: CalendarMirrorKey) {
        if (!hasPermissions()) {
            setMessage(key, "Allow Calendar access to remove this mirror.")
            return
        }
        try {
            provider.remove(key)
            saveMode(key, null)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            setMessage(key, "Couldn't remove the device calendar. Try again.")
        }
    }

    private fun saveMode(key: CalendarMirrorKey, mode: CalendarMirrorMode?): Boolean {
        val edit = preferences.edit()
        if (mode == null) edit.remove(key.encoded) else edit.putString(key.encoded, mode.name)
        if (edit.commit()) {
            _statuses.value = if (mode == null) _statuses.value - key
            else _statuses.value + (key to CalendarMirrorStatus(mode))
            return true
        }
        setMessage(key, "Couldn't save the calendar mirror setting.")
        return false
    }

    private fun setMessage(key: CalendarMirrorKey, message: String?) {
        val status = _statuses.value[key] ?: return
        _statuses.value = _statuses.value + (key to status.copy(message = message))
    }

    private fun sameCalendarInputs(previous: WorkspaceUiState, next: WorkspaceUiState) =
        previous.isInitialized == next.isInitialized &&
            previous.activeGroupId == next.activeGroupId &&
            previous.activeGroupName == next.activeGroupName &&
            previous.joinedGroups == next.joinedGroups &&
            previous.syncStatus == next.syncStatus &&
            previous.fileViews == next.fileViews &&
            previous.personalViews == next.personalViews &&
            previous.sharedPathSettings == next.sharedPathSettings &&
            previous.roster == next.roster &&
            previous.notesMap == next.notesMap

    companion object {
        val REQUIRED_PERMISSIONS = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
    }
}
