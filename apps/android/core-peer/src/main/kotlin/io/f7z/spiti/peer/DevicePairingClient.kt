package io.f7z.spiti.peer

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.notes_peer.DevicePairingHost
import uniffi.notes_peer.LocalNotes
import uniffi.notes_peer.PairingTransferResult
import uniffi.notes_peer.PeerDevice
import uniffi.notes_peer.isValidPairingToken
import uniffi.notes_peer.linkedDevicesAtStatePath
import uniffi.notes_peer.pairWithDevice
import uniffi.notes_peer.removeDeviceAtStatePath

/**
 * Thin Dispatchers.IO wrapper around `notes-peer` multi-device pairing and
 * linked-device revocation. Always passes `null` (never `""`) for omitted IDs.
 */
object DevicePairingClient {

    fun isValidToken(token: String): Boolean = isValidPairingToken(token)

    suspend fun startHost(
        activeGroup: LocalNotes,
        inactiveStatePaths: List<String>,
        displayName: String,
        avatar: ByteArray?,
        localFixture: Boolean = false,
    ): DevicePairingHost = withContext(Dispatchers.IO) {
        DevicePairingHost.start(
            activeGroup = activeGroup,
            inactiveStatePaths = inactiveStatePaths,
            displayName = displayName,
            avatar = avatar,
            localFixture = localFixture,
        )
    }

    suspend fun pair(
        token: String,
        identity: DeviceIdentity,
        existingGroupIds: List<String>,
        localFixture: Boolean = false,
    ): PairingTransferResult = withContext(Dispatchers.IO) {
        pairWithDevice(
            token = token,
            deviceId = identity.deviceId,
            deviceName = identity.deviceName,
            deviceClass = identity.deviceClass,
            existingGroupIds = existingGroupIds,
            localFixture = localFixture,
        )
    }

    suspend fun linkedDevices(statePath: String): List<PeerDevice> = withContext(Dispatchers.IO) {
        linkedDevicesAtStatePath(statePath)
    }

    suspend fun removeDevice(
        statePath: String,
        deviceId: String?,
        endpoint: String?,
    ): Boolean = withContext(Dispatchers.IO) {
        val cleanDeviceId = deviceId?.takeIf { it.isNotBlank() }
        val cleanEndpoint = endpoint?.takeIf { it.isNotBlank() }
        removeDeviceAtStatePath(statePath, cleanDeviceId, cleanEndpoint)
    }
}
