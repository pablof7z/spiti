package io.f7z.spiti.peer

import android.content.Context
import android.os.Build
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.UUID

@Serializable
data class DeviceIdentity(
    @SerialName("device_id") val deviceId: String,
    @SerialName("device_name") val deviceName: String,
    @SerialName("device_class") val deviceClass: String,
)

@Serializable
data class JoinedGroupEntry(
    val id: String,
    val name: String,
    val dir: String,
)

@Serializable
data class GroupRegistry(
    val groups: List<JoinedGroupEntry> = emptyList(),
    @SerialName("active_group_id") val activeGroupId: String? = null,
)

@Serializable
data class UserProfile(
    @SerialName("display_name") val displayName: String = "",
)

/**
 * Owns the Android app-private storage layout under `context.filesDir/spiti/`
 * matching iOS Application Support/Spiti/ semantics (protected by Android FBE
 * with `android:allowBackup="false"`).
 */
class LocalStorageLayout(private val context: Context) {
    private val json = Json {
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
    }

    val rootDir: File
        get() = File(context.filesDir, "spiti").apply { mkdirs() }

    val deviceIdentityFile: File get() = File(rootDir, "device-identity.json")
    val groupsFile: File get() = File(rootDir, "groups.json")
    val profileFile: File get() = File(rootDir, "profile.json")
    val profileAvatarFile: File get() = File(rootDir, "profile-avatar.jpg")
    val localSettingsFile: File get() = File(rootDir, "local-settings.json")

    fun groupDir(relativeDir: String): File = File(rootDir, relativeDir).apply { mkdirs() }
    fun workspaceSqlitePath(relativeDir: String): String =
        File(groupDir(relativeDir), "workspace.sqlite").absolutePath

    fun seenVersionsFile(relativeDir: String): File = File(groupDir(relativeDir), "seen-versions.json")
    fun personalViewsFile(relativeDir: String): File = File(groupDir(relativeDir), "personal-views.json")
    fun recentSearchesFile(relativeDir: String): File = File(groupDir(relativeDir), "recent-searches.json")

    fun loadOrCreateDeviceIdentity(): DeviceIdentity {
        if (deviceIdentityFile.exists()) {
            runCatching { json.decodeFromString<DeviceIdentity>(deviceIdentityFile.readText()) }
                .getOrNull()
                ?.let { return it }
        }
        val isTablet = context.resources.configuration.smallestScreenWidthDp >= 600
        val identity = DeviceIdentity(
            deviceId = UUID.randomUUID().toString().lowercase(),
            deviceName = Build.MODEL.ifBlank { "Android" },
            deviceClass = if (isTablet) "android-tablet" else "android",
        )
        atomicWriteText(deviceIdentityFile, json.encodeToString(identity))
        return identity
    }

    fun loadGroupRegistry(): GroupRegistry {
        if (!groupsFile.exists()) return GroupRegistry()
        return runCatching { json.decodeFromString<GroupRegistry>(groupsFile.readText()) }
            .getOrDefault(GroupRegistry())
    }

    fun saveGroupRegistry(registry: GroupRegistry) {
        atomicWriteText(groupsFile, json.encodeToString(registry))
    }

    fun allocateGroupDir(groupId: String): String {
        val safe = groupId.lowercase().replace(Regex("[^a-z0-9-]"), "")
        val rel = "groups/$safe"
        groupDir(rel)
        return rel
    }

    fun loadProfile(): UserProfile {
        if (!profileFile.exists()) return UserProfile()
        return runCatching { json.decodeFromString<UserProfile>(profileFile.readText()) }
            .getOrDefault(UserProfile())
    }

    fun saveProfile(profile: UserProfile) {
        atomicWriteText(profileFile, json.encodeToString(profile))
    }

    fun loadProfileAvatar(): ByteArray? =
        if (profileAvatarFile.exists()) runCatching { profileAvatarFile.readBytes() }.getOrNull() else null

    fun saveProfileAvatar(bytes: ByteArray?) {
        if (bytes == null) {
            profileAvatarFile.delete()
        } else {
            val tmp = File(profileAvatarFile.parentFile, "${profileAvatarFile.name}.tmp")
            tmp.writeBytes(bytes)
            tmp.renameTo(profileAvatarFile)
        }
    }

    fun atomicWriteText(target: File, text: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(target)) {
            target.writeText(text)
            tmp.delete()
        }
    }
}
