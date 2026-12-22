package io.f7z.spiti.plugins

import io.f7z.spiti.pluginkit.MentionEntity
import io.f7z.spiti.pluginkit.PluginCommandOutcome
import io.f7z.spiti.pluginkit.PluginEditorDecoration
import io.f7z.spiti.pluginkit.PluginEditorDecorationProviding
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginLauncherCommand
import io.f7z.spiti.pluginkit.PluginLauncherCommandProviding
import io.f7z.spiti.pluginkit.PluginMentionProviding
import io.f7z.spiti.pluginkit.SpitiUIPlugin
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PluginHostTests {
    @Test
    fun compiledPluginsExposeSettingsOnlyWhenConfigurable() {
        val host = SpitiPluginHost(scope = TestScope(StandardTestDispatcher()))
        val plugins = GeneratedPluginRegistry.compiledUIPlugins()
        assertEquals(GeneratedPluginRegistry.expectedProductionPluginIds, plugins.map { it.pluginId }.toSet())
        val mosaico = plugins.first { it.pluginId == "mosaico" }
        assertNotNull("Mosaico must expose a Settings entry", mosaico.appSettingsEntry(host))
        val pad = plugins.first { it.pluginId == "pad" }
        assertNull("Zero-config Pad plugin must not clutter Settings", pad.appSettingsEntry(host))
    }

    @Test
    fun registrationAuditDetectsBothRustAndKotlinDrift() {
        val expected = GeneratedPluginRegistry.expectedProductionPluginIds
        assertTrue("Expected mosaico in production plugins", "mosaico" in expected)
        assertTrue("Expected pad in production plugins", "pad" in expected)

        val healthy = PluginRegistrationAudit.verify(
            expectedProductionIds = expected,
            compiledKotlinIds = setOf("mosaico", "pad"),
            compiledRustIds = setOf("mosaico", "pad"),
        )
        assertTrue(healthy.isHealthy)

        // Drift case 1: omit a declared plugin from Rust while Kotlin still registers it.
        val missingRust = PluginRegistrationAudit.verify(
            expectedProductionIds = expected,
            compiledKotlinIds = setOf("mosaico", "pad"),
            compiledRustIds = setOf("pad"),
        )
        assertFalse(missingRust.isHealthy)
        assertEquals(setOf("mosaico"), missingRust.missingInRust)
        assertTrue(missingRust.missingInKotlin.isEmpty())

        // Drift case 2: omit a different plugin from Kotlin while Rust still loads it.
        val missingKotlin = PluginRegistrationAudit.verify(
            expectedProductionIds = expected,
            compiledKotlinIds = setOf("mosaico"),
            compiledRustIds = setOf("mosaico", "pad"),
        )
        assertFalse(missingKotlin.isHealthy)
        assertTrue(missingKotlin.missingInRust.isEmpty())
        assertEquals(setOf("pad"), missingKotlin.missingInKotlin)
    }

    @Test
    fun canonicalPluginCommandIdRejectsInvalidIdentifiers() {
        assertEquals("plugin.pad.all-comments", SpitiPluginHost.canonicalPluginCommandId("pad", "all-comments"))
        assertNull(SpitiPluginHost.canonicalPluginCommandId("pad", "pad.comment"))
        assertNull(SpitiPluginHost.canonicalPluginCommandId("Pad", "comment"))
        assertNull(SpitiPluginHost.canonicalPluginCommandId("pad", ""))
        assertNull(SpitiPluginHost.canonicalPluginCommandId("", "comment"))
    }

    @Test
    fun crashingPluginHookIsIsolatedFromHost() {
        val crashingPlugin = object :
            SpitiUIPlugin,
            PluginEditorDecorationProviding,
            PluginMentionProviding,
            PluginLauncherCommandProviding {
            override val pluginId: String = "crashy"
            override fun editorDecorations(logicalPath: String, context: PluginHostContext): List<PluginEditorDecoration> {
                error("boom in decorations")
            }
            override fun mentionEntities(query: String, context: PluginHostContext): List<MentionEntity> {
                error("boom in mentions")
            }
            override fun launcherCommands(context: PluginHostContext): List<PluginLauncherCommand> {
                error("boom in commands")
            }
        }
        val healthyPlugin = object : SpitiUIPlugin, PluginLauncherCommandProviding {
            override val pluginId: String = "healthy"
            override val displayName: String = "Healthy"
            override fun launcherCommands(context: PluginHostContext): List<PluginLauncherCommand> = listOf(
                PluginLauncherCommand(id = "ping", title = "Ping", perform = { PluginCommandOutcome.Handled }),
            )
        }
        val host = SpitiPluginHost(
            uiPlugins = listOf(crashingPlugin, healthyPlugin),
            scope = TestScope(StandardTestDispatcher()),
        )
        // Hooks run safely even if invoked when plugins are disabled or throwing.
        assertTrue(host.editorDecorations("/README").isEmpty())
        assertTrue(host.mentionEntities("").isEmpty())
        assertTrue(host.launcherCommands().isEmpty())
    }
}
