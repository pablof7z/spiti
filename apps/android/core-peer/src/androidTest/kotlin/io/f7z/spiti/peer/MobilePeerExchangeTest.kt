package io.f7z.spiti.peer

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.views.FontSizeSetting
import io.f7z.spiti.domain.views.ViewDocument
import io.f7z.spiti.domain.views.ViewEngineRuntime
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.PairedGroupResult
import uniffi.notes_peer.WorkspaceException
import java.io.File
import java.nio.file.Files
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class MobilePeerExchangeTest {
    private val androidCompanion = "Android companion"
    private val iPhoneCompanion = "iPhone companion"
    private val iPhoneAvatar = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x11, 0xFF.toByte(), 0xD9.toByte())
    private val androidAvatar = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x12, 0xFF.toByte(), 0xD9.toByte())

    @Test
    fun exchangesAndPairsDevicesWithIPhone() = runBlocking {
        val arguments = InstrumentationRegistry.getArguments()
        assumeTrue(arguments.getString("mobileExchange") == "true")
        val invite = requireNotNull(arguments.getString("mobileExchangeInvite"))
        val group = requireNotNull(arguments.getString("mobileExchangeGroup"))
        val pairingToken = requireNotNull(arguments.getString("mobileExchangePairingToken"))
        val inactiveIPhoneGroup = requireNotNull(arguments.getString("mobileExchangeInactiveGroup"))
        val offerFilename = requireNotNull(arguments.getString("mobileExchangeOfferFilename"))
        require(offerFilename.matches(Regex("mobile-exchange-[A-Za-z0-9]+")))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        AndroidDnsInit.init(context)
        ViewEngineRuntime.codec = ViewEngineBridge

        val notePath = "Exchange.md"
        val viewPath = "Exchange/Priorities.md"
        val sortTokens = listOf("-property:priority", "-updatedAt", "title")
        val assetPath = "assets/20261216-c0ffee01.jpg"
        val original = "# iPhone fixture\n\n- [ ] Café and 🍋\n"
        val edited = "# iPhone fixture\n\n- [x] Café and 🍋\n\nAndroid kept the Markdown.\n"
        val iPhoneAsset = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x01, 0xFF.toByte(), 0xD9.toByte())
        val androidAsset = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x02, 0xFF.toByte(), 0xD9.toByte())
        val iPhoneSettings = Json.parseToJsonElement(
            """{"appearance":{"font_size":"${FontSizeSetting.SMALL.rawValue}"},"exchange":"iphone"}""",
        )
        val androidSettings = """{"appearance":{"font_size":"xl"},"exchange":"android"}"""

        val workspace = Files.createTempDirectory(context.filesDir.toPath(), "mobile-exchange-").toFile()
        try {
            LocalNotes.open(workspace.resolve("workspace.sqlite").absolutePath).use { notes ->
                try {
                    notes.enroll(invite, localFixture = false)
                    assertEquals(group, notes.groupId())
                    notes.startSync()
                    awaitExchange("the iPhone's compound-sort View") {
                        notes.notes().any { it.path == viewPath } && notes.propertyRegistry()["priority"] == "number"
                    }
                    val currentViewSource = notes.notes().single { it.path == viewPath }.markdown
                    val view = checkNotNull(ViewDocument.parse(viewPath, currentViewSource))
                    assertEquals(sortTokens, view.sort.clauses.map { it.wireToken })
                    assertEquals(3L, view.sort.limit)
                    val updatedView = ViewDocument.serialize(view.copy(title = "Android priorities"), currentViewSource)
                    assertTrue(notes.saveNoteIfUnchanged(viewPath, currentViewSource, updatedView).saved)

                    notes.nudgeSync()

                    val originalPayload = Json.parseToJsonElement(
                        checkNotNull(ViewDocument.extractViewBlockJSON(currentViewSource)),
                    ).jsonObject
                    val expectedPayload = JsonObject(originalPayload + ("showMatchingCount" to JsonPrimitive(false)))
                    awaitExchange("the iPhone’s View option edit with its authored settings intact") {
                        val updatedViewSource = notes.notes().firstOrNull { it.path == viewPath }?.markdown
                        updatedViewSource?.let(ViewDocument::extractViewBlockJSON)
                            ?.let(Json::parseToJsonElement) == expectedPayload
                    }

                    notes.saveNote("Exchange/View Verified.md", "# Android verified the View settings\n")
                    notes.nudgeSync()

                    awaitExchange("the iPhone’s Markdown at $notePath") {
                        hasNote(notes, notePath, original)
                    }
                    awaitExchange("the iPhone’s workspace settings") {
                        notes.pathSettings()["/"]?.let(Json::parseToJsonElement) == iPhoneSettings
                    }
                    awaitExchange("the iPhone’s asset") {
                        notes.localAssetPath(assetPath)?.let { File(it).readBytes() }
                            ?.contentEquals(iPhoneAsset) == true
                    }

                    notes.saveNote(notePath, edited)
                    val androidAssetFile = File(workspace, "android-asset.jpg").apply { writeBytes(androidAsset) }
                    notes.importAssetFromFile(androidAssetFile.absolutePath, assetPath)
                    notes.setPathSettings("/", androidSettings)
                    notes.nudgeSync()

                    awaitExchange("iPhone's acknowledgment of the Android changes") {
                        notes.notes().any {
                            it.path == "Exchange/Verified.md" && it.markdown == "# iPhone verified the Android changes\n"
                        }
                    }

                    verifyPairingFromIPhone(workspace, notes, group, inactiveIPhoneGroup, pairingToken)
                    verifyPairingFromAndroid(workspace, notes, File(context.filesDir, offerFilename))
                } finally {
                    notes.pause()
                }
            }
        } finally {
            workspace.deleteRecursively()
        }
    }

    private suspend fun verifyPairingFromIPhone(
        workspace: File,
        original: LocalNotes,
        group: String,
        inactiveGroup: String,
        token: String,
    ) {
        val identity = DeviceIdentity(UUID.randomUUID().toString(), androidCompanion, "android")
        val transfer = DevicePairingClient.pair(token, identity, existingGroupIds = emptyList())
        assertEquals("iPhone", transfer.displayName)
        assertTrue(transfer.avatar?.contentEquals(iPhoneAvatar) == true)
        assertTrue(transfer.skippedGroupIds.isEmpty())
        assertEquals(2, transfer.groups.size)
        assertEquals(setOf(group, inactiveGroup), transfer.groups.map { it.groupId }.toSet())
        val active = transfer.groups.single { it.isActive }
        val inactive = transfer.groups.single { !it.isActive }
        assertEquals(group, active.groupId)
        assertEquals("Synthetic mobile exchange", active.groupName)
        assertEquals(inactiveGroup, inactive.groupId)
        assertEquals("iPhone's second group", inactive.groupName)
        LocalNotes.open(workspace.resolve("paired-inactive.sqlite").absolutePath).use { vault ->
            enroll(inactive, vault, identity)
        }
        LocalNotes.open(workspace.resolve("paired-active.sqlite").absolutePath).use { companion ->
            try {
                enroll(active, companion, identity)
                companion.startSync()
                awaitExchange("the paired Android device's initial sync") {
                    hasNote(companion, "Exchange/Verified.md", "# iPhone verified the Android changes\n")
                }
                companion.saveNote("Exchange/Android Companion.md", "# Android companion\n")
                companion.nudgeSync()
                awaitExchange("iPhone to revoke the paired Android") {
                    hasNote(original, "Exchange/Android Companion Revoked.md", "# Android companion revoked\n") &&
                        original.roster()?.members?.none { companion.endpointId() in it.endpoints } == true
                }
                companion.pause()
                try {
                    companion.synchronize()
                    fail("The revoked Android companion could still sync")
                } catch (_: WorkspaceException.ApprovalRequired) {
                    // The remote peers denied this endpoint after revocation.
                }
            } finally {
                companion.pause()
            }
        }
    }

    private suspend fun verifyPairingFromAndroid(workspace: File, original: LocalNotes, offer: File) {
        val inactivePath = workspace.resolve("android-inactive.sqlite").absolutePath
        val inactiveGroup = LocalNotes.open(inactivePath).use { inactive ->
            inactive.createGroup("Android's second group", "Android", localFixture = false)
            checkNotNull(inactive.groupId())
        }
        DevicePairingClient.startHost(
            activeGroup = original, inactiveStatePaths = listOf(inactivePath),
            displayName = "Android", avatar = androidAvatar,
        ).use { host ->
            coroutineScope {
                val hostResult = async { host.waitForPairing() }
                val pendingOffer = File(offer.parentFile, "${offer.name}.pending")
                try {
                    pendingOffer.writeText("${host.pairingToken()}\n$inactiveGroup\n")
                    check(pendingOffer.renameTo(offer)) { "Could not publish the Android pairing offer" }
                    awaitExchange("the paired iPhone's note") {
                        hasNote(original, "Exchange/iPhone Companion.md", "# iPhone companion\n")
                    }
                    assertEquals(iPhoneCompanion, hostResult.await())
                    val device = original.linkedDevices().single { it.deviceName == iPhoneCompanion }
                    assertEquals("iphone", device.deviceClass)
                    val deviceId = checkNotNull(device.deviceId)

                    assertTrue(DevicePairingClient.linkedDevices(inactivePath).any { it.deviceId == deviceId })
                    assertTrue(original.removeDevice(deviceId, null))
                    assertTrue(DevicePairingClient.removeDevice(inactivePath, deviceId, null))
                    assertFalse(original.linkedDevices().any { it.deviceId == deviceId })
                    assertFalse(DevicePairingClient.linkedDevices(inactivePath).any { it.deviceId == deviceId })

                    original.saveNote("Exchange/iPhone Companion Revoked.md", "# iPhone companion revoked\n")
                    original.nudgeSync()
                    awaitExchange("iPhone's verification of device revocation") {
                        hasNote(original, "Exchange/Revocation Verified.md", "# iPhone verified revocation\n")
                    }
                } finally {
                    host.cancel()
                    offer.delete()
                    pendingOffer.delete()
                }
            }
        }
    }

    private fun enroll(group: PairedGroupResult, notes: LocalNotes, identity: DeviceIdentity) {
        notes.enrollPaired(
            group.secretKey, group.peopleSnapshot, identity.deviceId,
            identity.deviceName, identity.deviceClass, localFixture = false,
        )
        assertEquals(group.groupId, notes.groupId())
        val roster = checkNotNull(notes.roster())
        assertEquals("iPhone", roster.members.single { it.id == roster.currentMemberId }.name)
    }

    private fun hasNote(notes: LocalNotes, path: String, markdown: String): Boolean =
        notes.notes().any { it.path == path && it.markdown == markdown }

    private suspend fun awaitExchange(phase: String, condition: () -> Boolean) {
        val received = withTimeoutOrNull(75_000) {
            while (!condition()) delay(200)
            true
        }
        assertTrue("Timed out waiting for $phase", received == true)
    }
}
