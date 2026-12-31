package io.f7z.spiti.extensions

import io.f7z.spiti.extensionpoints.CommandRegistry
import io.f7z.spiti.extensionpoints.EditorExtension
import io.f7z.spiti.extensionpoints.ExtensionHost
import io.f7z.spiti.extensionpoints.PluginCommandOutcome
import io.f7z.spiti.extensionpoints.PluginEditorDecoration
import io.f7z.spiti.extensionpoints.PluginLauncherCommand
import io.f7z.spiti.extensionpoints.SpitiModule
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExtensionHostTests {
    @Test
    fun compiledModulesExposeSettingsOnlyWhenConfigurable() {
        val host = SpitiExtensionHost(scope = TestScope(StandardTestDispatcher()))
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
        assertEquals("plugin.pad.all-comments", SpitiExtensionHost.canonicalPluginCommandId("pad", "all-comments"))
        assertNull(SpitiExtensionHost.canonicalPluginCommandId("pad", "pad.comment"))
        assertNull(SpitiExtensionHost.canonicalPluginCommandId("Pad", "comment"))
        assertNull(SpitiExtensionHost.canonicalPluginCommandId("pad", ""))
        assertNull(SpitiExtensionHost.canonicalPluginCommandId("", "comment"))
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
        val host = SpitiExtensionHost(
            modules = listOf(crashingModule, healthyModule),
            scope = TestScope(StandardTestDispatcher()),
        )
        assertTrue(host.editorDecorations("/home").isEmpty())
        assertTrue(host.mentionEntities("").isEmpty())
        assertEquals(listOf("plugin.healthy.ping"), host.launcherCommands().map { it.canonicalCommandId })
    }
}
