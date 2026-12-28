package io.f7z.spiti.domain.invites

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.views.CommandParameterID
import io.f7z.spiti.domain.views.OpenDisposition
import io.f7z.spiti.domain.views.SplitPaneSize
import java.io.ByteArrayOutputStream
import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.Locale

sealed class SpitiWorkspaceAddress {
    data object DefaultLocal : SpitiWorkspaceAddress() {
        override val wireHost: String = NotesInviteLinkParser.LOCAL_GROUP_TOKEN
    }
    data class Opaque(override val wireHost: String) : SpitiWorkspaceAddress()

    abstract val wireHost: String
}

/**
 * Pure domain codec boundary for canonical `spiti://` note URLs.
 * Implemented in `core-peer` by `SpitiDeepLinkNativeCodec` (UniFFI -> `notes_peer::workspace_url`),
 * with a pure JVM fallback for unit tests that run without JNI.
 */
interface SpitiDeepLinkCodec {
    fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress
    fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String?
    fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String? = null,
        disposition: OpenDisposition? = null,
        splitSize: SplitPaneSize? = null,
    ): String?
    fun parseNoteUrl(rawUrl: String): ParsedSpitiLink.NoteDeepLink?
}

sealed class ParsedSpitiLink {
    data class GroupInvite(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class DevicePairing(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class NoteDeepLink(
        val workspaceAddress: SpitiWorkspaceAddress,
        val groupId: String?,
        val path: String,
        val itemId: String? = null,
        val disposition: OpenDisposition = OpenDisposition.CURRENT_PANE,
        val splitSize: SplitPaneSize? = null,
        val canonicalUrl: String,
    ) : ParsedSpitiLink()
}

object NotesInviteLinkParser {
    const val INVITE_HTTPS_BASE = "https://notes.f7z.io/invite"
    const val PAIR_HTTPS_BASE = "https://notes.f7z.io/pair"
    const val INVITE_PREFIX = "peer."
    const val PAIR_PREFIX = "pair."
    const val LOCAL_GROUP_TOKEN = "local"
    const val MAX_INVITE_TOKEN_BYTES = 2048
    const val MAX_PAIR_TOKEN_BYTES = 512

    @Volatile
    var deepLinkCodec: SpitiDeepLinkCodec = UninitializedDeepLinkCodec

    private val trimPunctuationChars = setOf(
        '.', ',', ';', ':', '!', '?', '(', ')', '"', '\'', '<', '>', '[', ']', '{', '}'
    )

    fun isUrlSafeToken(token: String, maxBytes: Int): Boolean {
        val bytes = token.toByteArray(StandardCharsets.UTF_8)
        if (bytes.isEmpty() || bytes.size > maxBytes) return false
        return bytes.all { b ->
            val v = b.toInt() and 0xFF
            v in 'A'.code..'Z'.code ||
                v in 'a'.code..'z'.code ||
                v in '0'.code..'9'.code ||
                v == '-'.code ||
                v == '_'.code
        }
    }

    fun buildInviteHttpsUrl(token: String): String {
        require(isUrlSafeToken(token, MAX_INVITE_TOKEN_BYTES)) { "Invalid invite token" }
        return "$INVITE_HTTPS_BASE#$INVITE_PREFIX$token"
    }

    fun buildInviteAppUrl(token: String): String {
        require(isUrlSafeToken(token, MAX_INVITE_TOKEN_BYTES)) { "Invalid invite token" }
        return "spiti://invite#$INVITE_PREFIX$token"
    }

    fun buildPairHttpsUrl(token: String): String {
        require(isUrlSafeToken(token, MAX_PAIR_TOKEN_BYTES)) { "Invalid pairing token" }
        return "$PAIR_HTTPS_BASE#$PAIR_PREFIX$token"
    }

    fun buildPairAppUrl(token: String): String {
        require(isUrlSafeToken(token, MAX_PAIR_TOKEN_BYTES)) { "Invalid pairing token" }
        return "spiti://pair#$PAIR_PREFIX$token"
    }

    fun buildNoteUrl(
        groupId: String?,
        logicalPath: String,
        itemId: String? = null,
        disposition: OpenDisposition? = null,
        splitSize: SplitPaneSize? = null,
    ): String? {
        val address = deepLinkCodec.workspaceAddressForGroupId(groupId)
        return deepLinkCodec.formatNoteUrl(address, logicalPath, itemId, disposition, splitSize)
    }

    fun parse(rawUrl: String): ParsedSpitiLink? {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return null
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
        parseGroupInvite(uri)?.let { return it }
        parseDevicePairing(uri)?.let { return it }
        deepLinkCodec.parseNoteUrl(trimmed)?.let { return it }
        return null
    }

    fun parseGroupInvite(rawUrl: String): ParsedSpitiLink.GroupInvite? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        return parseGroupInvite(uri)
    }

    fun parseDevicePairing(rawUrl: String): ParsedSpitiLink.DevicePairing? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        return parseDevicePairing(uri)
    }

    fun parseNoteDeepLink(rawUrl: String): ParsedSpitiLink.NoteDeepLink? =
        deepLinkCodec.parseNoteUrl(rawUrl.trim())

    fun isSpitiNoteUrl(rawUrl: String?): Boolean =
        rawUrl?.let { parseNoteDeepLink(it) != null } == true

    fun extractInviteOrPairUrl(rawText: String): String? {
        val trimmed = rawText.trim()
        if (trimmed.isEmpty()) return null
        parseInviteOrPair(trimmed)?.let { return trimmed }
        for (token in trimmed.split(Regex("""\s+"""))) {
            val cleaned = token.trim { it in trimPunctuationChars }
            if (cleaned.isNotEmpty() && parseInviteOrPair(cleaned) != null) {
                return cleaned
            }
        }
        return null
    }

    private fun parseInviteOrPair(url: String): ParsedSpitiLink? {
        val uri = runCatching { URI(url) }.getOrNull() ?: return null
        return parseGroupInvite(uri) ?: parseDevicePairing(uri)
    }

    private fun parseGroupInvite(uri: URI): ParsedSpitiLink.GroupInvite? {
        if (uri.port != -1 || uri.rawUserInfo != null || uri.rawQuery != null) return null
        val fragment = uri.rawFragment ?: return null
        if (!fragment.startsWith(INVITE_PREFIX)) return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val path = uri.rawPath.orEmpty()
        val validOrigin = (scheme == "https" && host == "notes.f7z.io" && path == "/invite") ||
            (scheme == "spiti" && host == "invite" && path.isEmpty())
        if (!validOrigin) return null
        val token = fragment.drop(INVITE_PREFIX.length)
        if (!isUrlSafeToken(token, MAX_INVITE_TOKEN_BYTES)) return null
        return ParsedSpitiLink.GroupInvite(
            token = token,
            canonicalHttpsUrl = buildInviteHttpsUrl(token),
            deepLinkUrl = buildInviteAppUrl(token)
        )
    }

    private fun parseDevicePairing(uri: URI): ParsedSpitiLink.DevicePairing? {
        if (uri.port != -1 || uri.rawUserInfo != null || uri.rawQuery != null) return null
        val fragment = uri.rawFragment ?: return null
        if (!fragment.startsWith(PAIR_PREFIX)) return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val path = uri.rawPath.orEmpty()
        val validOrigin = (scheme == "https" && host == "notes.f7z.io" && path == "/pair") ||
            (scheme == "spiti" && host == "pair" && path.isEmpty())
        if (!validOrigin) return null
        val token = fragment.drop(PAIR_PREFIX.length)
        if (!isUrlSafeToken(token, MAX_PAIR_TOKEN_BYTES)) return null
        return ParsedSpitiLink.DevicePairing(
            token = token,
            canonicalHttpsUrl = buildPairHttpsUrl(token),
            deepLinkUrl = buildPairAppUrl(token)
        )
    }
}

/**
 * Fails loudly if `NotesInviteLinkParser.deepLinkCodec` is invoked before `SpitiApplication`
 * wires `SpitiDeepLinkNativeCodec` (or a JVM unit test installs its test double).
 */
private object UninitializedDeepLinkCodec : SpitiDeepLinkCodec {
    private fun unconfigured(): Nothing = error(
        "NotesInviteLinkParser.deepLinkCodec must be wired to SpitiDeepLinkNativeCodec before use."
    )

    override fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress = unconfigured()
    override fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String? = unconfigured()
    override fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String?,
        disposition: OpenDisposition?,
        splitSize: SplitPaneSize?,
    ): String? = unconfigured()
    override fun parseNoteUrl(rawUrl: String): ParsedSpitiLink.NoteDeepLink? = unconfigured()
}
