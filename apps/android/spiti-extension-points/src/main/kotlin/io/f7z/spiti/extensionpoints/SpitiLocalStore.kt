package io.f7z.spiti.extensionpoints

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.net.URI
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

sealed class SpitiLocalStoreException(message: String) : Exception(message) {
    class StorageFailure(detail: String) : SpitiLocalStoreException(detail)
    class InvalidNsec : SpitiLocalStoreException("Invalid signing key. Expected nsec1… or 64-character hex.")
    class InvalidRelayUrl : SpitiLocalStoreException("Invalid relay URL. Expected ws:// or wss://.")
}

/** Backing store for device-local plain K/V pairs (SharedPreferences in production, in-memory in tests). */
interface SpitiPlainStorage {
    fun getString(key: String): String?
    fun putString(key: String, value: String)
    fun remove(key: String)
}

/** Backing store for device-local secrets (AndroidKeyStore AES-GCM in production, in-memory in tests). */
interface SpitiSecretStorage {
    fun load(key: String): String?
    fun save(value: String, key: String)
    fun delete(key: String)
}

class SharedPreferencesPlainStorage(
    private val prefs: SharedPreferences,
) : SpitiPlainStorage {
    override fun getString(key: String): String? = prefs.getString(key, null)
    override fun putString(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }
    override fun remove(key: String) {
        prefs.edit().remove(key).apply()
    }
}

class InMemoryPlainStorage : SpitiPlainStorage {
    private val values = LinkedHashMap<String, String>()
    override fun getString(key: String): String? = values[key]
    override fun putString(key: String, value: String) {
        values[key] = value
    }
    override fun remove(key: String) {
        values.remove(key)
    }
}

class InMemorySecretStorage : SpitiSecretStorage {
    private val values = LinkedHashMap<String, String>()
    override fun load(key: String): String? =
        values[key]?.trim()?.takeIf { it.isNotEmpty() }
    override fun save(value: String, key: String) {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) values.remove(key) else values[key] = trimmed
    }
    override fun delete(key: String) {
        values.remove(key)
    }
}

/**
 * Android Keystore AES-256-GCM backed secret storage (`AndroidKeyStore`, device-local only).
 * Never backed up (`allowBackup="false"` in AndroidManifest.xml).
 */
class AndroidKeystoreSecretStorage(
    context: Context,
    prefsName: String = "spiti_local_secrets",
    private val keyAlias: String = "spiti.local.secret.aes",
) : SpitiSecretStorage {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(prefsName, Context.MODE_PRIVATE)

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(keyAlias, null) as? SecretKey)?.let { return it }
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    override fun load(key: String): String? {
        val encoded = prefs.getString(key, null) ?: return null
        return try {
            val combined = Base64.decode(encoded, Base64.NO_WRAP)
            if (combined.size <= 12) return null
            val iv = combined.copyOfRange(0, 12)
            val ciphertext = combined.copyOfRange(12, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ciphertext), Charsets.UTF_8).trim().takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
    }

    override fun save(value: String, key: String) {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) {
            delete(key)
            return
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
            val iv = cipher.iv
            val ciphertext = cipher.doFinal(trimmed.toByteArray(Charsets.UTF_8))
            val combined = ByteArray(iv.size + ciphertext.size)
            System.arraycopy(iv, 0, combined, 0, iv.size)
            System.arraycopy(ciphertext, 0, combined, iv.size, ciphertext.size)
            val encoded = Base64.encodeToString(combined, Base64.NO_WRAP)
            prefs.edit().putString(key, encoded).apply()
        } catch (e: Exception) {
            throw SpitiLocalStoreException.StorageFailure(e.message ?: "Keystore encryption failed")
        }
    }

    override fun delete(key: String) {
        prefs.edit().remove(key).apply()
    }
}

/**
 * Shared device-local K/V and secret store provided by Spiti+ to the host app and compiled plugins.
 * Mirrors `SpitiLocalStore.swift`: plain values live in SharedPreferences (`spiti.local.` prefix);
 * secrets live in AndroidKeyStore AES-GCM (`ThisDeviceOnly`). Never written to Loro.
 */
class SpitiLocalStore(
    private val plain: SpitiPlainStorage = InMemoryPlainStorage(),
    private val secrets: SpitiSecretStorage = InMemorySecretStorage(),
    private val prefix: String = "spiti.local.",
) {
    object Keys {
        const val NOSTR_NSEC = "nostr.nsec"
        const val NOSTR_RELAY = "nostr.relay"
    }

    private val _revision = MutableStateFlow(0)
    val revision: StateFlow<Int> = _revision.asStateFlow()

    fun string(key: String): String? =
        plain.getString(prefix + key)?.trim()?.takeIf { it.isNotEmpty() }

    fun set(value: String?, key: String) {
        val trimmed = value?.trim().orEmpty()
        if (trimmed.isEmpty()) {
            plain.remove(prefix + key)
        } else {
            plain.putString(prefix + key, trimmed)
        }
        broadcastChange()
    }

    fun secret(key: String): String? = secrets.load(key)

    fun hasSecret(key: String): Boolean = secret(key) != null

    fun setSecret(value: String?, key: String) {
        val trimmed = value?.trim().orEmpty()
        if (trimmed.isEmpty()) {
            secrets.delete(key)
        } else {
            secrets.save(trimmed, key)
        }
        broadcastChange()
    }

    private fun broadcastChange() {
        _revision.value = _revision.value + 1
    }

    companion object {
        fun forContext(context: Context): SpitiLocalStore {
            val appCtx = context.applicationContext
            val prefs = appCtx.getSharedPreferences("spiti_local_store", Context.MODE_PRIVATE)
            return SpitiLocalStore(
                plain = SharedPreferencesPlainStorage(prefs),
                secrets = AndroidKeystoreSecretStorage(appCtx),
            )
        }

        /** Validates that a non-empty relay URL uses `ws://` or `wss://` with a non-empty host. */
        fun isValidRelayUrl(raw: String): Boolean {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return true
            return try {
                val uri = URI(trimmed)
                val scheme = uri.scheme?.lowercase()
                (scheme == "wss" || scheme == "ws") && !uri.host.isNullOrBlank()
            } catch (_: Exception) {
                false
            }
        }

        /** Validates that a non-empty signing key is either a bech32 `nsec1…` (63 chars) or 64-char hex. */
        fun isValidNsec(raw: String): Boolean {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return true
            if (trimmed.startsWith("nsec1")) {
                val body = trimmed.removePrefix("nsec1")
                if (body.length != 58) return false
                val bech32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
                return body.all { it in bech32 }
            }
            if (trimmed.length == 64) {
                return trimmed.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
            }
            return false
        }
    }
}
