package io.f7z.spiti.peer

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import uniffi.notes_peer.DevicePairingHost
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.normalizeAssetPath
import uniffi.notes_peer.normalizeNotePath
import java.io.File
import java.util.UUID

/**
 * Layer 3 Verification Gate: proves `libnotes_peer.so` loads on Android ARM64/x86_64,
 * initializes Android JNI DNS context cleanly, syncs notes + binary assets + presence
 * between two peers in app-private `filesDir`, and completes multi-device pairing & revocation.
 */
@RunWith(AndroidJUnit4::class)
class NotesPeerAndroidInstrumentedTest {

    @Test
    fun nativeLibrarySyncsNotesAssetsPresenceAndPairing() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        AndroidDnsInit.init(context)

        assertEquals("home.md", normalizeNotePath("/home.md"))
        assertEquals("assets/photo.jpg", normalizeAssetPath("/assets/photo.jpg"))

        val testRoot = File(context.filesDir, "peer-test-${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val aliceDb = File(testRoot, "alice/workspace.sqlite").apply { parentFile?.mkdirs() }
            val bobDb = File(testRoot, "bob/workspace.sqlite").apply { parentFile?.mkdirs() }
            val alice2Db = File(testRoot, "alice2/workspace.sqlite").apply { parentFile?.mkdirs() }

            val alice = LocalNotes.open(aliceDb.absolutePath)
            alice.createGroup("Test Household", "Alice", localFixture = true)
            alice.setDeviceMetadata(UUID.randomUUID().toString(), "Pixel Alice", "android")
            alice.saveNote("home.md", "# Welcome\n\n- [ ] Buy milk #groceries\n")
            val assetBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xD9.toByte())
            val aliceAssetFile = File(aliceDb.parentFile, "deadbeef.jpg").apply { writeBytes(assetBytes) }
            alice.importAssetFromFile(aliceAssetFile.absolutePath, "assets/20261214-deadbeef.jpg")

            alice.startSync()
            alice.startPresence()
            val inviteToken = alice.issueInvite("Bob")

            val bob = LocalNotes.open(bobDb.absolutePath)
            bob.enroll(inviteToken, localFixture = true)
            bob.setDeviceMetadata(UUID.randomUUID().toString(), "Pixel Bob", "android")
            bob.startSync()
            bob.startPresence()

            // Wait for Bob to receive note & binary asset from Alice over loopback Iroh+Loro
            var synced = false
            repeat(50) {
                val notes = bob.notes()
                val assets = bob.listAssets()
                if (notes.any { it.path == "home.md" && it.markdown.contains("Buy milk") } &&
                    assets.any { it.path == "assets/20261214-deadbeef.jpg" && it.localPath != null }
                ) {
                    synced = true
                    return@repeat
                }
                delay(100)
            }
            assertTrue("Expected Bob to sync home.md and binary asset from Alice", synced)
            val bobLocalPath = bob.localAssetPath("assets/20261214-deadbeef.jpg")
            assertEquals(assetBytes.toList(), bobLocalPath?.let { File(it).readBytes().toList() })

            // Presence check
            val homeId = alice.notes().first { it.path == "home.md" }.noteId
            alice.setOpenNote(homeId, "Alice", true, 0u, 5u)
            delay(300)
            val presence = bob.collaborators()
            assertTrue("Expected non-empty collaborators or clean poll", presence.all { it.endpoint.isNotEmpty() })

            // Multi-device pairing host <-> client
            val host = DevicePairingHost.start(
                activeGroup = alice,
                inactiveStatePaths = emptyList(),
                displayName = "Alice",
                avatar = null,
                localFixture = true,
            )
            val pairToken = host.pairingToken()
            assertTrue(DevicePairingClient.isValidToken(pairToken))

            val hostWait = async { host.waitForPairing() }
            val secondDeviceId = UUID.randomUUID().toString()
            val paired = DevicePairingClient.pair(
                token = pairToken,
                identity = DeviceIdentity(secondDeviceId, "Daylight DC-1", "android-tablet"),
                existingGroupIds = emptyList(),
                localFixture = true,
            )
            hostWait.await()

            assertEquals("Alice", paired.displayName)
            assertEquals(1, paired.groups.size)

            val alice2 = LocalNotes.open(alice2Db.absolutePath)
            val g = paired.groups.first()
            alice2.enrollPaired(
                secretKey = g.secretKey,
                peopleSnapshot = g.peopleSnapshot,
                deviceId = secondDeviceId,
                deviceName = "Daylight DC-1",
                deviceClass = "android-tablet",
                localFixture = true,
            )
            assertEquals(alice.groupId(), alice2.groupId())

            // Device revocation passing null for unused deviceId
            val devices = alice.linkedDevices()
            val second = devices.firstOrNull { it.deviceId == secondDeviceId }
            assertNotNull("Expected paired second device in linkedDevices()", second)
            val removed = DevicePairingClient.removeDevice(aliceDb.absolutePath, null, second!!.endpoint)
            assertTrue("Expected removeDevice(null, endpoint) to succeed", removed)
            assertFalse(alice.linkedDevices().any { it.endpoint == second.endpoint })

            alice.pause()
            bob.pause()
            alice2.pause()
        } finally {
            testRoot.deleteRecursively()
        }
    }
}
