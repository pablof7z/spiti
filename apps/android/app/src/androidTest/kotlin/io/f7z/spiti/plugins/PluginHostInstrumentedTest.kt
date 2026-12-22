package io.f7z.spiti.plugins

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.FfiMountBinding
import uniffi.notes_peer.FfiResolvedPath
import uniffi.notes_peer.LocalNotes
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class PluginHostInstrumentedTest {

    private fun openTempPeer(groupName: String): Triple<File, File, LocalNotes> {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(ctx.cacheDir, "plugin-host-test-${UUID.randomUUID()}").apply { mkdirs() }
        val dbFile = File(dir, "workspace.sqlite")
        val peer = LocalNotes.open(dbFile.absolutePath)
        peer.createGroup(groupName, "Tester", localFixture = true)
        return Triple(dir, dbFile, peer)
    }

    @Test
    fun packagedRustAndKotlinRegistriesMatchExpectedProductionPlugins() {
        val (dir, _, peer) = openTempPeer("Registry Check")
        try {
            val rustIds = peer.compiledPlugins().map { it.id }.toSet()
            val kotlinIds = GeneratedPluginRegistry.compiledUIPlugins().map { it.pluginId }.toSet()
            val report = PluginRegistrationAudit.verify(
                expectedProductionIds = GeneratedPluginRegistry.expectedProductionPluginIds,
                compiledKotlinIds = kotlinIds,
                compiledRustIds = rustIds,
            )
            assertTrue(
                "Registration drift detected: missingInRust=${report.missingInRust}, missingInKotlin=${report.missingInKotlin}",
                report.isHealthy,
            )
        } finally {
            peer.close()
            dir.deleteRecursively()
        }
    }

    @Test
    fun unavailableFallbackCreatesNoNoteAndRealNoteWinsOnCollision() {
        val (dir, _, peer) = openTempPeer("Fallback & Precedence")
        try {
            val initialCount = peer.notes().size

            // Mount a compiled plugin (mosaico) and an uncompiled plugin (unknown-ext)
            peer.upsertPluginMount(
                FfiMountBinding(
                    id = "m-mosaico",
                    mountPath = "/mosaico",
                    pattern = null,
                    pluginId = "mosaico",
                    optionsJson = "{}",
                ),
            )
            peer.upsertPluginMount(
                FfiMountBinding(
                    id = "m-unknown",
                    mountPath = "/synced-ext",
                    pattern = null,
                    pluginId = "unknown-ext",
                    optionsJson = "{}",
                ),
            )

            // Compiled plugin is available app-wide without per-group enablement
            val compiledRes = peer.resolvePath("/mosaico")
            assertTrue("Expected Plugin, got $compiledRes", compiledRes is FfiResolvedPath.Plugin)

            // Uncompiled synced plugin -> UnavailablePlugin
            val missingRes = peer.resolvePath("/synced-ext")
            assertTrue("Expected UnavailablePlugin, got $missingRes", missingRes is FfiResolvedPath.UnavailablePlugin)

            // Fallback created no note
            assertEquals(initialCount, peer.notes().size)

            // Real note at the same path MUST win over plugin mount
            peer.saveNote("mosaico.md", "# Real Note Wins\n\nBody")
            val collisionRes = peer.resolvePath("/mosaico")
            assertTrue("Expected real note (Loro) to win, got $collisionRes", collisionRes is FfiResolvedPath.Loro)
        } finally {
            peer.close()
            dir.deleteRecursively()
        }
    }
}
