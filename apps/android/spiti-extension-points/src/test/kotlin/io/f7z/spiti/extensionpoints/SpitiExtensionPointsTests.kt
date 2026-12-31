package io.f7z.spiti.extensionpoints

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SpitiExtensionPointsTests {
    @Test
    fun localStorePlainAndSecretRoundTripAndValidation() {
        val store = SpitiLocalStore(
            plain = InMemoryPlainStorage(),
            secrets = InMemorySecretStorage(),
        )
        assertNull(store.string(SpitiLocalStore.Keys.NOSTR_RELAY))
        assertFalse(store.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC))

        store.set("  wss://relay.example.com  ", SpitiLocalStore.Keys.NOSTR_RELAY)
        assertEquals("wss://relay.example.com", store.string(SpitiLocalStore.Keys.NOSTR_RELAY))
        assertEquals(1, store.revision.value)

        val validHex = "a".repeat(64)
        store.setSecret(validHex, SpitiLocalStore.Keys.NOSTR_NSEC)
        assertTrue(store.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC))
        assertEquals(validHex, store.secret(SpitiLocalStore.Keys.NOSTR_NSEC))
        assertEquals(2, store.revision.value)

        store.setSecret("", SpitiLocalStore.Keys.NOSTR_NSEC)
        assertFalse(store.hasSecret(SpitiLocalStore.Keys.NOSTR_NSEC))

        assertTrue(SpitiLocalStore.isValidRelayUrl(""))
        assertTrue(SpitiLocalStore.isValidRelayUrl("wss://relay.example.com"))
        assertTrue(SpitiLocalStore.isValidRelayUrl("ws://127.0.0.1:7777"))
        assertFalse(SpitiLocalStore.isValidRelayUrl("https://relay.example.com"))
        assertFalse(SpitiLocalStore.isValidRelayUrl("not a url"))

        assertTrue(SpitiLocalStore.isValidNsec(""))
        assertTrue(SpitiLocalStore.isValidNsec("0123456789abcdef".repeat(4)))
        assertTrue(SpitiLocalStore.isValidNsec("nsec1" + "q".repeat(58)))
        assertFalse(SpitiLocalStore.isValidNsec("nsec1short"))
        assertFalse(SpitiLocalStore.isValidNsec("not-a-key"))
    }

    @Test
    fun runPluginHookSafelyIsolatesExceptions() {
        val result = runPluginHookSafely(fallback = "safe") {
            error("simulated plugin crash")
        }
        assertEquals("safe", result)
    }

    @Test
    fun minimalModuleRegistersZeroSettingsEntries() {
        val module = object : SpitiModule {
            override val id: String = "sample"
            override fun register(host: ExtensionHost) {}
        }
        val host = ExtensionHost(object : SpitiServices {})
        host.register(module)
        assertTrue(host.chrome.appSettingsEntries().isEmpty())
    }
}
