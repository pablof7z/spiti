package io.f7z.spiti

import android.app.Application
import io.f7z.spiti.calendar.DeviceCalendarMirror
import io.f7z.spiti.domain.invites.NotesInviteLinkParser
import io.f7z.spiti.peer.AndroidDnsInit
import io.f7z.spiti.peer.LocalStorageLayout
import io.f7z.spiti.peer.SpitiDeepLinkNativeCodec
import io.f7z.spiti.state.WorkspaceStore
import java.io.File

class SpitiApplication : Application() {

    lateinit var storageLayout: LocalStorageLayout
        private set

    lateinit var workspaceStore: WorkspaceStore
        private set

    lateinit var deviceCalendarMirror: DeviceCalendarMirror
        private set

    override fun onCreate() {
        super.onCreate()
        NotesInviteLinkParser.deepLinkCodec = SpitiDeepLinkNativeCodec
        AndroidDnsInit.init(this)
        storageLayout = LocalStorageLayout(this)
        workspaceStore = WorkspaceStore(
            context = this,
            storageLayout = storageLayout,
        )
        deviceCalendarMirror = DeviceCalendarMirror(this, workspaceStore.uiState)
    }

    /**
     * Resets persisted app-private workspace storage and configures loopback fixture mode
     * for isolated instrumentation tests before activity launch.
     */
    suspend fun resetForInstrumentationTest(localFixture: Boolean = true) {
        workspaceStore.resetForTest(localFixture = localFixture)
        val root = File(filesDir, "spiti")
        if (root.exists()) {
            root.deleteRecursively()
        }
        workspaceStore.reloadAfterTestReset()
    }
}
