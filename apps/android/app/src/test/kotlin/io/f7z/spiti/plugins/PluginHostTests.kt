package io.f7z.spiti.plugins

import io.f7z.spiti.pluginkit.CommandRegistry
import io.f7z.spiti.pluginkit.EditorExtension
import io.f7z.spiti.pluginkit.ExtensionHost
import io.f7z.spiti.pluginkit.PluginCommandOutcome
import io.f7z.spiti.pluginkit.PluginEditorDecoration
import io.f7z.spiti.pluginkit.PluginLauncherCommand
import io.f7z.spiti.pluginkit.SpitiModule
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PluginHostTests {
    @Test
    fun compiledModulesExposeSettingsOnlyWhenConfigurable() {
        val host = SpitiPluginHost(scope = TestScope(StandardTestDispatcher()))
        assertEquals(
            SpitiModules.expectedProductionModuleIds,
            host.extensionHost.registeredModules.map { it.id }.toSet(),
        )
        val settingsIds = host.appSettingsEntries().map { it.id }
        assertEquals(listOf("mosaico"), settingsIds)
    }

    @Test
    fun registrationAuditDetectsBothRustAndKotlinDrift() {
        val expected = SpitiModules.expectedProductionModuleIds
        assertTrue("Expected mosaico in production modules", "mosaico" in expected)
        assertTrue("Expected pad in production modules", "pad" in expected)

        val healthy = PluginRegistrationAudit.verify(
            expectedProductionIds = expected,
            compiledKotlinIds = setOf("mosaico", "pad"),
            compiledRustIds = setOf("mosaico", "pad"),
        )
        assertTrue(healthy.isHealthy)

        val missingRust = PluginRegistrationAudit.verify(
            expectedProductionIds = expected,
            compiledKotlinIds = setOf("mosaico", "pad"),
            compiledRustIds = setOf("pad"),
        )
        assertFalse(missingRust.isHealthy)
        assertEquals(setOf("mosaico"), missingRust.missingInRust)
        assertTrue(missingRust.missingInKotlin.isEmpty())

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
    fun crashingModuleHookIsIsolatedFromHost() {
        val crashingModule = object : SpitiModule {
            override val id: String = "crashy"
            override fun register(host: ExtensionHost) {
                host.editor.registerExtension(
                    object : EditorExtension {
                        override val moduleId: String = "crashy"
                        override fun decorations(logicalPath: String): List<PluginEditorDecoration> {
                            error("boom in decorations")
                        }
                    },
                )
                host.editor.registerMentions { error("boom in mentions") }
                host.commands.register(
                    CommandRegistry.Provider(
                        moduleId = "crashy",
                        displayName = "Crashy",
                        commands = { error("boom in commands") },
                    ),
                )
            }
        }
        val healthyModule = object : SpitiModule {
            override val id: String = "healthy"
            override val displayName: String = "Healthy"
            override fun register(host: ExtensionHost) {
                host.commands.register(
                    CommandRegistry.Provider(
                        moduleId = "healthy",
                        displayName = "Healthy",
                        commands = {
                            listOf(
                                PluginLauncherCommand(id = "ping", title = "Ping", perform = { PluginCommandOutcome.Handled }),
                            )
                        },
                    ),
                )
            }
        }
        val host = SpitiPluginHost(
            modules = listOf(crashingModule, healthyModule),
            scope = TestScope(StandardTestDispatcher()),
        )
        assertTrue(host.editorDecorations("/home").isEmpty())
        assertTrue(host.mentionEntities("").isEmpty())
        assertEquals(listOf("plugin.healthy.ping"), host.launcherCommands().map { it.canonicalCommandId })
    }
}
