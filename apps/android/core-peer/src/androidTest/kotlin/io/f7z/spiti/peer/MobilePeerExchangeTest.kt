package io.f7z.spiti.peer

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.LocalNotes
import java.nio.file.Files

@RunWith(AndroidJUnit4::class)
class MobilePeerExchangeTest {
    @Test
    fun exchangesNoteSettingsAndAssetWithIPhone() = runBlocking {
        val arguments = InstrumentationRegistry.getArguments()
        assumeTrue(arguments.getString("mobileExchange") == "true")
        val invite = requireNotNull(arguments.getString("mobileExchangeInvite"))
        val group = requireNotNull(arguments.getString("mobileExchangeGroup"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        AndroidDnsInit.init(context)

        val notePath = "Exchange/README.md"
        val assetPath = "assets/20261216-c0ffee01.jpg"
        val original = "# iPhone fixture\n\n- [ ] Café and 🍋\n"
        val edited = "# iPhone fixture\n\n- [x] Café and 🍋\n\nAndroid kept the Markdown.\n"
        val iPhoneAsset = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x01, 0xFF.toByte(), 0xD9.toByte())
        val androidAsset = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x02, 0xFF.toByte(), 0xD9.toByte())
        val iPhoneSettings = Json.parseToJsonElement("""{"appearance":{"font_size":"s"},"exchange":"iphone"}""")
        val androidSettings = """{"appearance":{"font_size":"xl"},"exchange":"android"}"""

        val workspace = Files.createTempDirectory(context.filesDir.toPath(), "mobile-exchange-").toFile()
        try {
            LocalNotes.open(workspace.resolve("workspace.sqlite").absolutePath).use { notes ->
                try {
                    notes.enroll(invite, localFixture = false)
                    assertEquals(group, notes.groupId())
                    notes.startSync()
                    awaitExchange("iPhone's Markdown, settings and asset") {
                        notes.notes().firstOrNull { it.path == notePath }?.markdown == original &&
                            notes.pathSettings()["/"]?.let(Json::parseToJsonElement) == iPhoneSettings &&
                            notes.readAsset(assetPath)?.contentEquals(iPhoneAsset) == true
                    }

                    notes.saveNote(notePath, edited)
                    notes.saveAsset(assetPath, androidAsset)
                    notes.setPathSettings("/", androidSettings)
                    notes.nudgeSync()

                    awaitExchange("iPhone's acknowledgment of the Android changes") {
                        notes.notes().any {
                            it.path == "Exchange/Verified.md" && it.markdown == "# iPhone verified the Android changes\n"
                        }
                    }
                } finally {
                    notes.pause()
                }
            }
        } finally {
            workspace.deleteRecursively()
        }
    }

    private suspend fun awaitExchange(phase: String, condition: () -> Boolean) {
        val received = withTimeoutOrNull(75_000) {
            while (!condition()) delay(200)
            true
        }
        assertTrue("Timed out waiting for $phase", received == true)
    }
}
