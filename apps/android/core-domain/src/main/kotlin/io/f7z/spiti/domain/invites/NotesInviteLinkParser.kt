package io.f7z.spiti.domain.invites

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.io.ByteArrayOutputStream
import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.Locale

sealed class ParsedSpitiLink {
    data class GroupInvite(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class DevicePairing(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class NoteDeepLink(
        val groupId: String?,
        val path: String,
        val itemId: String? = null,
        val canonicalUrl: String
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

    fun slugifyGroupName(name: String): String {
        val out = StringBuilder()
        var prevDash = false
        for (ch in name) {
            val isAsciiAlphaNum = ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9'
            if (isAsciiAlphaNum) {
                out.append(ch.lowercaseChar())
                prevDash = false
            } else if (out.isNotEmpty() && !prevDash) {
                out.append('-')
                prevDash = true
            }
        }
        while (out.endsWith("-")) {
            out.setLength(out.length - 1)
        }
        return out.toString()
    }

    fun buildNoteUri(groupName: String?, logicalPath: String, itemId: String? = null): String? {
        val trimmed = logicalPath.trim()
        if (trimmed.isEmpty()) return null
        val normalizedPath = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
        val slug = groupName?.let(::slugifyGroupName).orEmpty()
        val host = slug.ifEmpty { LOCAL_GROUP_TOKEN }
        val sb = StringBuilder("spiti://")
        sb.append(host)
        sb.append(percentEncodeQueryValue(normalizedPath))
        if (!itemId.isNullOrEmpty()) {
            sb.append("?item=").append(percentEncodeQueryValue(itemId))
        }
        return sb.toString()
    }

    fun buildNoteDeepLinkUrl(groupId: String?, path: String, itemId: String? = null): String? {
        val normalizedPath = WorkspacePath.normalize(path) ?: return null
        val normalizedGroup = when {
            groupId.isNullOrBlank() || groupId.equals(LOCAL_GROUP_TOKEN, ignoreCase = true) -> LOCAL_GROUP_TOKEN
            else -> MemberReference.parseUuid(groupId) ?: return null
        }
        val sb = StringBuilder("spiti://note?")
        sb.append("group=").append(normalizedGroup)
        sb.append("&path=").append(percentEncodeQueryValue(normalizedPath))
        if (!itemId.isNullOrEmpty()) {
            sb.append("&item=").append(percentEncodeQueryValue(itemId))
        }
        return sb.toString()
    }

    fun parse(rawUrl: String): ParsedSpitiLink? {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return null
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
        parseGroupInvite(uri)?.let { return it }
        parseDevicePairing(uri)?.let { return it }
        parseNoteDeepLink(uri)?.let { return it }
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

    fun parseNoteDeepLink(rawUrl: String): ParsedSpitiLink.NoteDeepLink? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        return parseNoteDeepLink(uri)
    }

    fun isSpitiNoteUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrBlank()) return false
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return false
        return uri.scheme?.equals("spiti", ignoreCase = true) == true &&
            uri.host?.equals("note", ignoreCase = true) == true
    }

    /**
     * Extracts the first valid invite or device-pairing URL from pasted/shared text.
     */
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

    private fun parseNoteDeepLink(uri: URI): ParsedSpitiLink.NoteDeepLink? {
        if (!uri.scheme.equals("spiti", ignoreCase = true)) return null
        if (!uri.host.equals("note", ignoreCase = true)) return null
        val rawQuery = uri.rawQuery ?: return null
        val params = parseQueryParams(rawQuery)
        val rawPath = params["path"] ?: ""
        val normalizedPath = WorkspacePath.normalize(rawPath) ?: return null

        val rawGroup = params["group"]?.trim()
        val parsedGroup = if (!rawGroup.isNullOrEmpty() && !rawGroup.equals(LOCAL_GROUP_TOKEN, ignoreCase = true)) {
            MemberReference.parseUuid(rawGroup) ?: return null
        } else {
            null
        }
        val itemId = params["item"]?.takeIf { it.isNotEmpty() }
        val canonicalUrl = buildNoteDeepLinkUrl(parsedGroup, normalizedPath, itemId) ?: return null
        return ParsedSpitiLink.NoteDeepLink(
            groupId = parsedGroup,
            path = normalizedPath,
            itemId = itemId,
            canonicalUrl = canonicalUrl
        )
    }

    private fun parseQueryParams(rawQuery: String): Map<String, String> {
        val result = linkedMapOf<String, String>()
        for (pair in rawQuery.split('&')) {
            if (pair.isEmpty()) continue
            val eq = pair.indexOf('=')
            val key = percentDecodeUtf8(if (eq >= 0) pair.substring(0, eq) else pair)
            val value = if (eq >= 0) percentDecodeUtf8(pair.substring(eq + 1)) else ""
            if (!result.containsKey(key)) {
                result[key] = value
            }
        }
        return result
    }

    private fun percentEncodeQueryValue(value: String): String {
        val bytes = value.toByteArray(StandardCharsets.UTF_8)
        val sb = StringBuilder(bytes.size)
        for (b in bytes) {
            val c = b.toInt() and 0xFF
            val keep = c in 'A'.code..'Z'.code ||
                c in 'a'.code..'z'.code ||
                c in '0'.code..'9'.code ||
                c == '-'.code || c == '.'.code || c == '_'.code || c == '~'.code ||
                c == '/'.code || c == '+'.code || c == ':'.code
            if (keep) {
                sb.append(c.toChar())
            } else {
                sb.append('%')
                sb.append("0123456789ABCDEF"[c ushr 4])
                sb.append("0123456789ABCDEF"[c and 0x0F])
            }
        }
        return sb.toString()
    }

    private fun percentDecodeUtf8(raw: String): String {
        if (!raw.contains('%')) return raw
        val out = ByteArrayOutputStream(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch == '%' && i + 2 < raw.length) {
                val hi = Character.digit(raw[i + 1], 16)
                val lo = Character.digit(raw[i + 2], 16)
                if (hi >= 0 && lo >= 0) {
                    out.write((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            val utf8 = ch.toString().toByteArray(StandardCharsets.UTF_8)
            out.write(utf8)
            i++
        }
        return String(out.toByteArray(), StandardCharsets.UTF_8)
    }
}
