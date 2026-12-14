package io.f7z.spiti.domain.agent

import java.net.URI
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Base64
import java.util.Locale

interface AgentAuthSigner {
    val endpointId: String
    fun sign(payload: ByteArray): ByteArray
}

object AgentAuthSigning {
    const val DEFAULT_BASE_URL = "https://notes.f7z.io/agent"
    const val PAYLOAD_VERSION = "spiti-agent-v1"
    const val HEADER_GROUP = "X-Spiti-Group"
    const val HEADER_ENDPOINT = "X-Spiti-Endpoint"
    const val HEADER_TIMESTAMP = "X-Spiti-Timestamp"
    const val HEADER_SIGNATURE = "X-Spiti-Signature"

    private val base64UrlNoPad = Base64.getUrlEncoder().withoutPadding()

    fun sha256Hex(data: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(data)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            val v = b.toInt() and 0xFF
            sb.append("0123456789abcdef"[v ushr 4])
            sb.append("0123456789abcdef"[v and 0x0F])
        }
        return sb.toString()
    }

    fun base64UrlEncodeNoPad(data: ByteArray): String =
        base64UrlNoPad.encodeToString(data)

    /**
     * Resolves the canonical `<pathAndQuery>` starting at `/v1/...` by stripping any scheme/host,
     * fragment, configured base URL prefix (such as `/agent`), or proxy prefix before `/v1/`.
     */
    fun canonicalRoutePathAndQuery(rawPathOrUrl: String, baseUrl: String? = null): String {
        val raw = rawPathOrUrl.trim()
        val (rawPath, rawQuery) = extractPathAndQuery(raw)
        var path = rawPath

        if (!baseUrl.isNullOrBlank()) {
            val basePath = extractPathAndQuery(baseUrl.trim()).first.trimEnd('/')
            if (basePath.isNotEmpty() && basePath != "/" && path.startsWith("$basePath/")) {
                path = path.removePrefix(basePath)
            }
        }

        val v1Index = path.indexOf("/v1/")
        if (v1Index > 0) {
            path = path.substring(v1Index)
        } else if (!path.startsWith("/")) {
            path = "/$path"
        }

        return if (rawQuery != null) "$path?$rawQuery" else path
    }

    private fun extractPathAndQuery(input: String): Pair<String, String?> {
        val withoutFragment = input.substringBefore('#')
        if (withoutFragment.contains("://")) {
            val uri = runCatching { URI(withoutFragment) }.getOrNull()
            if (uri != null) {
                val path = uri.rawPath?.takeIf { it.isNotEmpty() } ?: "/"
                val query = uri.rawQuery ?: if (withoutFragment.contains('?')) "" else null
                return path to query
            }
        }
        val qIdx = withoutFragment.indexOf('?')
        return if (qIdx >= 0) {
            val path = withoutFragment.substring(0, qIdx).ifEmpty { "/" }
            val query = withoutFragment.substring(qIdx + 1)
            path to query
        } else {
            withoutFragment.ifEmpty { "/" } to null
        }
    }

    fun canonicalPayload(
        method: String,
        pathAndQuery: String,
        groupId: String,
        timestampSeconds: Long,
        body: ByteArray = ByteArray(0),
        baseUrl: String? = null
    ): ByteArray {
        val canonicalRoute = canonicalRoutePathAndQuery(pathAndQuery, baseUrl)
        val canonical = listOf(
            PAYLOAD_VERSION,
            method.uppercase(Locale.ROOT),
            canonicalRoute,
            groupId.trim().lowercase(Locale.ROOT),
            timestampSeconds.toString(),
            sha256Hex(body)
        ).joinToString("\n")
        return canonical.toByteArray(StandardCharsets.UTF_8)
    }

    fun buildAuthHeaders(
        method: String,
        pathAndQuery: String,
        groupId: String,
        body: ByteArray = ByteArray(0),
        signer: AgentAuthSigner,
        timestampSeconds: Long = System.currentTimeMillis() / 1000L,
        baseUrl: String? = null
    ): Map<String, String> {
        val normalizedGroupId = groupId.trim().lowercase(Locale.ROOT)
        val payload = canonicalPayload(
            method = method,
            pathAndQuery = pathAndQuery,
            groupId = normalizedGroupId,
            timestampSeconds = timestampSeconds,
            body = body,
            baseUrl = baseUrl
        )
        val signature = signer.sign(payload)
        return linkedMapOf(
            HEADER_GROUP to normalizedGroupId,
            HEADER_ENDPOINT to signer.endpointId,
            HEADER_TIMESTAMP to timestampSeconds.toString(),
            HEADER_SIGNATURE to base64UrlEncodeNoPad(signature)
        )
    }
}
