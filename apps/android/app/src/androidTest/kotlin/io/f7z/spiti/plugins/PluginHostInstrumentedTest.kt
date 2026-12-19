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
import uniffi.notes_peer.FfiUnavailableReason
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
    fun perGroupEnablementIsDefaultOffIsolatedAndPersistsAcrossRestart() {
        val (dirA, dbFileA, peerA) = openTempPeer("Group A")
        val (dirB, _, peerB) = openTempPeer("Group B")
        try {
            // Default off in both groups
            assertTrue(peerA.pluginGroupConfig().enabled.isEmpty())
            assertTrue(peerB.pluginGroupConfig().enabled.isEmpty())

            // Enable pad in Group A only
            peerA.setPluginEnabled("pad", true)
            assertTrue("pad" in peerA.pluginGroupConfig().enabled)
            assertFalse("pad" in peerB.pluginGroupConfig().enabled)

            // Reopen Group A and confirm persistence
            peerA.close()
            val reopenedA = LocalNotes.open(dbFileA.absolutePath)
            try {
                assertTrue("pad" in reopenedA.pluginGroupConfig().enabled)
                reopenedA.setPluginEnabled("pad", false)
                assertFalse("pad" in reopenedA.pluginGroupConfig().enabled)
            } finally {
                reopenedA.close()
            }
        } finally {
            peerB.close()
            dirA.deleteRecursively()
            dirB.deleteRecursively()
        }
    }

    @Test
    fun unavailableFallbackCreatesNoNoteAndRealNoteWinsOnCollision() {
        val (dir, _, peer) = openTempPeer("Fallback & Precedence")
        try {
            val initialCount = peer.notes().size

            // Mount a disabled compiled plugin (mosaico) and an uncompiled plugin (unknown-ext)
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

            // Disabled compiled plugin -> UnavailablePlugin(DISABLED_IN_GROUP)
            val disabledRes = peer.resolvePath("/mosaico")
            assertTrue("Expected UnavailablePlugin, got $disabledRes", disabledRes is FfiResolvedPath.UnavailablePlugin)
            assertEquals(
                FfiUnavailableReason.DISABLED_IN_GROUP,
                (disabledRes as FfiResolvedPath.UnavailablePlugin).reason,
            )

            // Uncompiled synced plugin (enabled in group on another device) -> UnavailablePlugin(NOT_COMPILED)
            peer.setPluginEnabled("unknown-ext", true)
            val missingRes = peer.resolvePath("/synced-ext")
            assertTrue("Expected UnavailablePlugin, got $missingRes", missingRes is FfiResolvedPath.UnavailablePlugin)
            assertEquals(
                FfiUnavailableReason.NOT_COMPILED,
                (missingRes as FfiResolvedPath.UnavailablePlugin).reason,
            )

            // Neither fallback created a note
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
