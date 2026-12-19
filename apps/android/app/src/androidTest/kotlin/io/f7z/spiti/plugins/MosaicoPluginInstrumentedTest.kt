package io.f7z.spiti.plugins

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiResolvedPath
import uniffi.notes_peer.LocalNotes
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class MosaicoPluginInstrumentedTest {

    @Test
    fun mosaicoMountAndLocalConfigWireThroughLiveRustPeer() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(ctx.cacheDir, "mosaico-plugin-test-${UUID.randomUUID()}").apply { mkdirs() }
        val dbFile = File(dir, "workspace.sqlite")
        val peer = LocalNotes.open(dbFile.absolutePath)
        try {
            peer.createGroup("Mosaico Test", "Pablo", localFixture = true)
            peer.setPluginEnabled("mosaico", true)
            peer.setPluginLocalConfig("mosaico", """{"relay_url":"wss://relay.example.com"}""")
            peer.upsertPluginMount(
                FfiMountBinding(
                    id = "m-1",
                    mountPath = "/mosaico",
                    pattern = null,
                    pluginId = "mosaico",
                    optionsJson = "{}",
                ),
            )
            val mounts = peer.workspaceMountPoints()
            assertEquals(1, mounts.size)
            assertEquals("/mosaico", mounts[0].logicalPath)
            assertEquals("mosaico", mounts[0].pluginId)
            assertTrue("Expected mosaico mount to be available when enabled", mounts[0].available)

            val resolved = peer.resolvePath("/mosaico")
            assertTrue("Expected FfiResolvedPath.Plugin, got $resolved", resolved is FfiResolvedPath.Plugin)
            assertEquals("mosaico", (resolved as FfiResolvedPath.Plugin).pluginId)
        } finally {
            peer.close()
            dir.deleteRecursively()
        }
    }
}
