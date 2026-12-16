package io.f7z.spiti.state

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import io.f7z.spiti.domain.agent.AgentAuthSigner
import io.f7z.spiti.domain.agent.AgentAuthSigning
import io.f7z.spiti.domain.agent.AgentCachePayload
import io.f7z.spiti.domain.agent.AgentClientError
import io.f7z.spiti.domain.agent.AgentCreateSessionRequest
import io.f7z.spiti.domain.agent.AgentRenameSessionRequest
import io.f7z.spiti.domain.agent.AgentSendMessageRequest
import io.f7z.spiti.domain.agent.AgentSendResult
import io.f7z.spiti.domain.agent.AgentServerStatus
import io.f7z.spiti.domain.agent.AgentSessionDetail
import io.f7z.spiti.domain.agent.AgentSessionStatus
import io.f7z.spiti.domain.agent.AgentSessionSummary
import io.f7z.spiti.domain.agent.AgentSessionsEnvelope
import io.f7z.spiti.domain.agent.AgentSseParser
import io.f7z.spiti.domain.agent.AgentStopResult
import io.f7z.spiti.domain.agent.AgentStreamEvent
import io.f7z.spiti.domain.agent.AgentTranscriptItem
import io.f7z.spiti.domain.agent.AgentTurnStatus
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Headers
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.sse.EventSource
import okhttp3.sse.EventSourceListener
import okhttp3.sse.EventSources
import uniffi.notes_peer.LocalNotes
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

private val Context.agentPrefsDataStore: DataStore<Preferences> by preferencesDataStore(name = "agent_prefs")

object AgentPreferenceKeys {
    private const val RETIRED_DEFAULT_URL = "https://agent.f7z.io"

    fun normalizeGroupId(groupId: String): String =
        groupId.trim().lowercase(Locale.ROOT)

    fun disabledKey(groupId: String): Preferences.Key<Boolean> =
        booleanPreferencesKey("spiti-agent-disabled-${normalizeGroupId(groupId)}")

    fun endpointKey(groupId: String): Preferences.Key<String> =
        stringPreferencesKey("spiti-agent-endpoint-${normalizeGroupId(groupId)}")

    fun normalizeEndpointOrNull(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val noTrailingSlash = trimmed.trimEnd('/')
        if (noTrailingSlash.equals(RETIRED_DEFAULT_URL, ignoreCase = true)) {
            return null
        }
        val parsed = noTrailingSlash.toHttpUrlOrNull() ?: return null
        if ((parsed.scheme != "http" && parsed.scheme != "https") || parsed.host.isBlank()) {
            return null
        }
        return noTrailingSlash
    }

    fun isValidEndpointInput(raw: String): Boolean {
        val trimmed = raw.trim()
        return trimmed.isEmpty() || normalizeEndpointOrNull(trimmed) != null
    }
}

interface AgentPreferencesStore {
    suspend fun isEnabled(groupId: String): Boolean
    suspend fun setEnabled(groupId: String, enabled: Boolean)
    suspend fun endpointUrl(groupId: String): String
    suspend fun setEndpointUrl(groupId: String, rawUrl: String)
    suspend fun removeGroup(groupId: String)
}

class DataStoreAgentPreferences(
    private val dataStore: DataStore<Preferences>,
) : AgentPreferencesStore {

    constructor(context: Context) : this(context.agentPrefsDataStore)

    override suspend fun isEnabled(groupId: String): Boolean {
        val prefs = dataStore.data.first()
        val disabled = prefs[AgentPreferenceKeys.disabledKey(groupId)] ?: false
        return !disabled
    }

    override suspend fun setEnabled(groupId: String, enabled: Boolean) {
        val key = AgentPreferenceKeys.disabledKey(groupId)
        dataStore.edit { prefs ->
            prefs[key] = !enabled
        }
    }

    override suspend fun endpointUrl(groupId: String): String {
        val prefs = dataStore.data.first()
        val raw = prefs[AgentPreferenceKeys.endpointKey(groupId)]
        return AgentPreferenceKeys.normalizeEndpointOrNull(raw) ?: AgentAuthSigning.DEFAULT_BASE_URL
    }

    override suspend fun setEndpointUrl(groupId: String, rawUrl: String) {
        val key = AgentPreferenceKeys.endpointKey(groupId)
        val normalized = AgentPreferenceKeys.normalizeEndpointOrNull(rawUrl)
        dataStore.edit { prefs ->
            if (normalized == null) {
                prefs.remove(key)
            } else {
                prefs[key] = normalized
            }
        }
    }

    override suspend fun removeGroup(groupId: String) {
        dataStore.edit { prefs ->
            prefs.remove(AgentPreferenceKeys.disabledKey(groupId))
            prefs.remove(AgentPreferenceKeys.endpointKey(groupId))
        }
    }
}

class PeerAgentAuthSigner(
    private val peer: LocalNotes,
) : AgentAuthSigner {
    override val endpointId: String
        get() = peer.endpointId()

    override fun sign(payload: ByteArray): ByteArray =
        peer.signAgentAuth(payload)
}

object AgentLogRedactor {
    private const val SIGNATURE_HEADER_LOWER = "x-spiti-signature"
    private const val REDACTED = "[REDACTED]"

    fun redactHeaders(headers: Headers): Map<String, String> {
        val out = linkedMapOf<String, String>()
        for (i in 0 until headers.size) {
            val name = headers.name(i)
            val value = if (name.equals(SIGNATURE_HEADER_LOWER, ignoreCase = true)) {
                REDACTED
            } else {
                headers.value(i)
            }
            out[name] = value
        }
        return out
    }

    fun formatAuditLine(
        method: String,
        canonicalRoute: String,
        statusCode: Int?,
        headers: Headers,
        requestBodyBytes: Long = 0L,
    ): String {
        val safeHeaders = redactHeaders(headers)
            .entries
            .joinToString(", ") { (k, v) -> "$k=$v" }
        val statusText = statusCode?.toString() ?: "error"
        return "agent_http method=$method route=$canonicalRoute status=$statusText body_bytes=$requestBodyBytes headers={$safeHeaders}"
    }
}

interface AgentBackend {
    suspend fun fetchStatus(groupId: String): AgentServerStatus
    suspend fun listSessions(groupId: String): List<AgentSessionSummary>
    suspend fun createSession(groupId: String, title: String?): AgentSessionSummary
    suspend fun fetchSessionDetail(groupId: String, sessionId: String): AgentSessionDetail
    suspend fun renameSession(groupId: String, sessionId: String, title: String): AgentSessionSummary
    suspend fun deleteSession(groupId: String, sessionId: String)
    suspend fun sendMessage(
        groupId: String,
        sessionId: String,
        clientMessageId: String,
        text: String,
        streamingBehavior: String? = null,
    ): AgentSendResult
    suspend fun stopTurn(groupId: String, sessionId: String): AgentStopResult
    fun streamEvents(groupId: String, sessionId: String, afterSeq: Int): Flow<AgentStreamEvent>
}

class OkHttpAgentClient(
    baseUrl: String,
    private val signer: AgentAuthSigner,
    okHttpClient: OkHttpClient = OkHttpClient(),
    private val diagnosticLogger: ((String) -> Unit)? = null,
) : AgentBackend {

    private val normalizedBaseUrl: String = baseUrl.trim().trimEnd('/')

    private val redactingInterceptor = Interceptor { chain ->
        val request = chain.request()
        val canonicalRoute = AgentAuthSigning.canonicalRoutePathAndQuery(
            rawPathOrUrl = request.url.toString(),
            baseUrl = normalizedBaseUrl,
        )
        val reqBodyLen = runCatching { request.body?.contentLength() ?: 0L }.getOrDefault(0L)
        var statusCode: Int? = null
        try {
            val response = chain.proceed(request)
            statusCode = response.code
            response
        } finally {
            diagnosticLogger?.invoke(
                AgentLogRedactor.formatAuditLine(
                    method = request.method,
                    canonicalRoute = canonicalRoute,
                    statusCode = statusCode,
                    headers = request.headers,
                    requestBodyBytes = reqBodyLen,
                )
            )
        }
    }

    private val client: OkHttpClient = okHttpClient.newBuilder()
        .apply {
            interceptors().add(0, redactingInterceptor)
        }
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

    private val statusClient: OkHttpClient = client.newBuilder()
        .readTimeout(10, TimeUnit.SECONDS)
        .build()

    private val sseClient: OkHttpClient = client.newBuilder()
        .readTimeout(300, TimeUnit.SECONDS)
        .build()

    private val sseFactory = EventSources.createFactory(sseClient)

    private fun buildSignedRequest(
        method: String,
        routePath: String,
        groupId: String,
        bodyBytes: ByteArray = ByteArray(0),
        extraHeaders: Map<String, String> = emptyMap(),
    ): Request {
        val normalizedGroupId = AgentPreferenceKeys.normalizeGroupId(groupId)
        val fullUrl = "$normalizedBaseUrl$routePath"
        if (fullUrl.toHttpUrlOrNull() == null) {
            throw AgentClientError.Unconfigured
        }
        val authHeaders = AgentAuthSigning.buildAuthHeaders(
            method = method,
            pathAndQuery = fullUrl,
            groupId = normalizedGroupId,
            body = bodyBytes,
            signer = signer,
            baseUrl = normalizedBaseUrl,
        )
        val builder = Request.Builder().url(fullUrl)
        when (method.uppercase(Locale.ROOT)) {
            "GET" -> builder.get()
            "DELETE" -> builder.delete()
            else -> {
                val requestBody = if (bodyBytes.isNotEmpty()) {
                    bodyBytes.toRequestBody(JSON_MEDIA_TYPE)
                } else {
                    ByteArray(0).toRequestBody(null)
                }
                builder.method(method.uppercase(Locale.ROOT), requestBody)
            }
        }
        if (bodyBytes.isNotEmpty()) {
            builder.header("Content-Type", "application/json")
        }
        for ((k, v) in extraHeaders) {
            builder.header(k, v)
        }
        for ((k, v) in authHeaders) {
            builder.header(k, v)
        }
        return builder.build()
    }

    private suspend fun execute(
        httpClient: OkHttpClient,
        method: String,
        routePath: String,
        groupId: String,
        bodyBytes: ByteArray = ByteArray(0),
    ): String = withContext(Dispatchers.IO) {
        val request = buildSignedRequest(
            method = method,
            routePath = routePath,
            groupId = groupId,
            bodyBytes = bodyBytes,
        )
        val call = httpClient.newCall(request)
        suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation {
                call.cancel()
            }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isCancelled || call.isCanceled()) {
                        cont.cancel()
                    } else {
                        cont.resumeWithException(
                            AgentClientError.Offline("Can\u2019t reach the household agent right now.")
                        )
                    }
                }

                override fun onResponse(call: Call, response: Response) {
                    response.use { res ->
                        val responseBody = runCatching { res.body?.string().orEmpty() }.getOrDefault("")
                        if (res.isSuccessful) {
                            cont.resume(responseBody)
                        } else {
                            cont.resumeWithException(mapHttpError(res.code, responseBody))
                        }
                    }
                }
            })
        }
    }

    override suspend fun fetchStatus(groupId: String): AgentServerStatus {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val raw = execute(statusClient, "GET", "/v1/groups/$gid/status", gid)
        return agentJson.decodeFromString(AgentServerStatus.serializer(), raw)
    }

    override suspend fun listSessions(groupId: String): List<AgentSessionSummary> {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val raw = execute(client, "GET", "/v1/groups/$gid/sessions", gid)
        return agentJson.decodeFromString(AgentSessionsEnvelope.serializer(), raw).sessions
    }

    override suspend fun createSession(groupId: String, title: String?): AgentSessionSummary {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val body = agentJson.encodeToString(AgentCreateSessionRequest(title = title))
            .toByteArray(StandardCharsets.UTF_8)
        val raw = execute(client, "POST", "/v1/groups/$gid/sessions", gid, body)
        return agentJson.decodeFromString(AgentSessionSummary.serializer(), raw)
    }

    override suspend fun fetchSessionDetail(groupId: String, sessionId: String): AgentSessionDetail {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        val raw = execute(client, "GET", "/v1/groups/$gid/sessions/$sid", gid)
        return agentJson.decodeFromString(AgentSessionDetail.serializer(), raw)
    }

    override suspend fun renameSession(
        groupId: String,
        sessionId: String,
        title: String,
    ): AgentSessionSummary {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        val body = agentJson.encodeToString(AgentRenameSessionRequest(title = title))
            .toByteArray(StandardCharsets.UTF_8)
        val raw = execute(client, "PATCH", "/v1/groups/$gid/sessions/$sid", gid, body)
        return agentJson.decodeFromString(AgentSessionSummary.serializer(), raw)
    }

    override suspend fun deleteSession(groupId: String, sessionId: String) {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        execute(client, "DELETE", "/v1/groups/$gid/sessions/$sid", gid)
    }

    override suspend fun sendMessage(
        groupId: String,
        sessionId: String,
        clientMessageId: String,
        text: String,
        streamingBehavior: String?,
    ): AgentSendResult {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        val body = agentJson.encodeToString(
            AgentSendMessageRequest(
                clientMessageId = clientMessageId,
                text = text,
                streamingBehavior = streamingBehavior,
            )
        ).toByteArray(StandardCharsets.UTF_8)
        val raw = execute(client, "POST", "/v1/groups/$gid/sessions/$sid/messages", gid, body)
        return agentJson.decodeFromString(AgentSendResult.serializer(), raw)
    }

    override suspend fun stopTurn(groupId: String, sessionId: String): AgentStopResult {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        val raw = execute(client, "POST", "/v1/groups/$gid/sessions/$sid/stop", gid)
        return if (raw.isBlank()) {
            AgentStopResult(status = "stopped")
        } else {
            agentJson.decodeFromString(AgentStopResult.serializer(), raw)
        }
    }

    override fun streamEvents(
        groupId: String,
        sessionId: String,
        afterSeq: Int,
    ): Flow<AgentStreamEvent> = callbackFlow {
        val gid = AgentPreferenceKeys.normalizeGroupId(groupId)
        val sid = sessionId.trim().lowercase(Locale.ROOT)
        val routePath = "/v1/groups/$gid/sessions/$sid/stream"
        val extra = linkedMapOf("Accept" to "text/event-stream")
        if (afterSeq > 0) {
            extra["Last-Event-ID"] = afterSeq.toString()
        }

        val request = try {
            withContext(Dispatchers.IO) {
                buildSignedRequest(
                    method = "GET",
                    routePath = routePath,
                    groupId = gid,
                    extraHeaders = extra,
                )
            }
        } catch (t: Throwable) {
            close(t)
            return@callbackFlow
        }

        val cancelledLocally = AtomicBoolean(false)
        var lastSeq = afterSeq

        val listener = object : EventSourceListener() {
            override fun onEvent(
                eventSource: EventSource,
                id: String?,
                type: String?,
                data: String,
            ) {
                val parsedId = id?.trim()?.toIntOrNull()
                if (parsedId != null) {
                    lastSeq = parsedId
                }
                val eventName = type?.trim().takeUnless { it.isNullOrEmpty() } ?: return
                val decoded = AgentSseParser.decodeEvent(
                    seq = lastSeq,
                    name = eventName,
                    jsonString = data,
                ) ?: return
                trySend(decoded)
            }

            override fun onClosed(eventSource: EventSource) {
                close()
            }

            override fun onFailure(
                eventSource: EventSource,
                t: Throwable?,
                response: Response?,
            ) {
                if (cancelledLocally.get() || !isActive) {
                    close()
                    return
                }
                if (response != null) {
                    val body = runCatching { response.body?.string().orEmpty() }.getOrDefault("")
                    val mapped = if (response.code in 401..403 || response.code == 423 || response.code == 404) {
                        mapHttpError(response.code, body)
                    } else {
                        AgentClientError.ServerError(
                            response.code,
                            "Lost the connection to the household agent.",
                        )
                    }
                    close(mapped)
                    return
                }
                if (t is CancellationException) {
                    close()
                } else {
                    close(AgentClientError.Offline("Lost the connection to the household agent."))
                }
            }
        }

        val eventSource = sseFactory.newEventSource(request, listener)
        awaitClose {
            cancelledLocally.set(true)
            eventSource.cancel()
        }
    }

    companion object {
        private val JSON_MEDIA_TYPE = "application/json".toMediaType()
        private val agentJson = Json {
            ignoreUnknownKeys = true
            encodeDefaults = false
        }

        internal fun mapHttpError(statusCode: Int, responseBody: String): AgentClientError {
            return when (statusCode) {
                401, 403 -> AgentClientError.Unauthorized
                404 -> {
                    val code = runCatching {
                        val obj = agentJson.parseToJsonElement(responseBody) as? JsonObject
                        (obj?.get("error") as? JsonPrimitive)?.contentOrNull
                    }.getOrNull()
                    when (code) {
                        "group_not_configured" -> AgentClientError.GroupNotConfigured
                        "session_not_found" -> AgentClientError.ServerError(404, "Session not found.")
                        else -> AgentClientError.ServerError(
                            404,
                            "Couldn\u2019t connect to a household agent at this address.",
                        )
                    }
                }
                423 -> AgentClientError.Paused
                else -> AgentClientError.ServerError(
                    statusCode,
                    "The household agent couldn\u2019t complete that request.",
                )
            }
        }
    }
}

data class AgentSendPromptOutcome(
    val sessionId: String?,
    val succeeded: Boolean,
)

@Serializable
private data class AgentSeqCachePayload(
    val groupID: String,
    val lastEventSeqBySession: Map<String, Int> = emptyMap(),
)

data class AgentUiState(
    val groupId: String? = null,
    val isEnabled: Boolean = false,
    val hasCheckedConnection: Boolean = false,
    val isLocalFolderOnly: Boolean = false,
    val isPaused: Boolean = false,
    val isLoadingSessions: Boolean = false,
    val isOffline: Boolean = false,
    val unavailabilityMessage: String? = null,
    val endpointUrl: String = AgentAuthSigning.DEFAULT_BASE_URL,
    val sessions: List<AgentSessionSummary> = emptyList(),
    val transcripts: Map<String, List<AgentTranscriptItem>> = emptyMap(),
    val streamingSessionIds: Set<String> = emptySet(),
    val sendErrorMessage: String? = null,
) {
    val canStartSession: Boolean
        get() = isEnabled && hasCheckedConnection && !isOffline && !isPaused && unavailabilityMessage == null

    val statusText: String
        get() = when {
            !isEnabled -> "Off"
            isLoadingSessions -> "Checking\u2026"
            isOffline -> "Offline"
            isPaused -> "Paused"
            unavailabilityMessage != null -> "Unavailable"
            hasCheckedConnection -> "Connected"
            else -> "Unchecked"
        }
}

class AgentStore(
    private val context: Context? = null,
    private val preferences: AgentPreferencesStore = requireNotNull(context) {
        "Provide either Context or a custom AgentPreferencesStore"
    }.let { DataStoreAgentPreferences(it) },
    private val backendFactory: (endpointUrl: String, signer: AgentAuthSigner) -> AgentBackend = { url, signer ->
        OkHttpAgentClient(baseUrl = url, signer = signer)
    },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) {
    private data class PendingClientMessage(
        val text: String,
        val clientMessageId: String,
    )

    private val stateLock = Any()

    private val _uiState = MutableStateFlow(AgentUiState())
    val uiState: StateFlow<AgentUiState> = _uiState.asStateFlow()

    private var activeBackend: AgentBackend? = null
    private var activeSigner: AgentAuthSigner? = null
    private var activeEndpoint: String? = null
    private var activeCacheFile: File? = null
    private var connectionId: String = UUID.randomUUID().toString()
    private var sessionRefreshId: String? = null

    private val lastEventSeqBySession = mutableMapOf<String, Int>()
    private val streamJobs = mutableMapOf<String, Job>()
    private val streamTokenBySession = mutableMapOf<String, String>()
    private val pendingClientMessageBySession = mutableMapOf<String, PendingClientMessage>()
    private var pendingCacheSaveJob: Job? = null

    private val backendIfEnabled: AgentBackend?
        get() = if (_uiState.value.isEnabled) activeBackend else null

    suspend fun removeGroup(groupId: String) {
        if (_uiState.value.groupId == AgentPreferenceKeys.normalizeGroupId(groupId)) {
            configure(groupId = null, peer = null)
        }
        preferences.removeGroup(groupId)
    }

    suspend fun configure(
        groupId: String?,
        peer: LocalNotes?,
        isLocalFolderOnly: Boolean = false,
        cacheDirectory: File? = null,
    ) {
        val normalizedGroupId = groupId?.let(AgentPreferenceKeys::normalizeGroupId)?.takeIf { it.isNotEmpty() }
        val prev = _uiState.value
        val changedGroup = prev.groupId != normalizedGroupId || prev.isLocalFolderOnly != isLocalFolderOnly

        if (changedGroup) {
            resetConnection(clearData = true)
        }

        if (isLocalFolderOnly) {
            synchronized(stateLock) {
                activeBackend = null
                activeSigner = null
                activeEndpoint = null
                activeCacheFile = null
            }
            _uiState.update {
                it.copy(
                    groupId = normalizedGroupId,
                    isLocalFolderOnly = true,
                    isEnabled = false,
                    unavailabilityMessage = "Switch to a household group to use the Agent.",
                )
            }
            return
        }

        if (normalizedGroupId == null || peer == null) {
            synchronized(stateLock) {
                activeBackend = null
                activeSigner = null
                activeEndpoint = null
                activeCacheFile = null
            }
            _uiState.update {
                it.copy(
                    groupId = normalizedGroupId,
                    isLocalFolderOnly = false,
                    isEnabled = false,
                    unavailabilityMessage = "Join or create a household group to use the Agent.",
                )
            }
            return
        }

        val enabled = preferences.isEnabled(normalizedGroupId)
        val endpoint = preferences.endpointUrl(normalizedGroupId)
        val cacheFile = resolveCacheFile(normalizedGroupId, cacheDirectory)

        val signer = PeerAgentAuthSigner(peer)
        synchronized(stateLock) {
            activeCacheFile = cacheFile
            activeSigner = signer
            if (changedGroup || activeEndpoint != endpoint || activeBackend == null) {
                activeEndpoint = endpoint
                activeBackend = backendFactory(endpoint, signer)
            }
        }

        _uiState.update {
            it.copy(
                groupId = normalizedGroupId,
                isLocalFolderOnly = false,
                isEnabled = enabled,
                endpointUrl = endpoint,
                unavailabilityMessage = if (enabled) null else it.unavailabilityMessage,
            )
        }

        if (changedGroup || _uiState.value.sessions.isEmpty()) {
            loadCache(normalizedGroupId)
        }
    }

    suspend fun configureWithCustomBackend(
        groupId: String,
        backend: AgentBackend,
        cacheDirectory: File? = null,
        endpointUrl: String? = null,
    ) {
        val normalizedGroupId = AgentPreferenceKeys.normalizeGroupId(groupId)
        resetConnection(clearData = true)
        val enabled = preferences.isEnabled(normalizedGroupId)
        val resolvedEndpoint = endpointUrl?.let(AgentPreferenceKeys::normalizeEndpointOrNull)
            ?: preferences.endpointUrl(normalizedGroupId)
        val cacheFile = cacheDirectory?.let { resolveCacheFile(normalizedGroupId, it) }

        synchronized(stateLock) {
            activeBackend = backend
            activeSigner = null
            activeEndpoint = resolvedEndpoint
            activeCacheFile = cacheFile
        }
        _uiState.update {
            it.copy(
                groupId = normalizedGroupId,
                isLocalFolderOnly = false,
                isEnabled = enabled,
                endpointUrl = resolvedEndpoint,
                unavailabilityMessage = null,
            )
        }
        loadCache(normalizedGroupId)
    }

    suspend fun isEnabledForGroup(groupId: String): Boolean =
        preferences.isEnabled(AgentPreferenceKeys.normalizeGroupId(groupId))

    suspend fun endpointForGroup(groupId: String): String =
        preferences.endpointUrl(AgentPreferenceKeys.normalizeGroupId(groupId))

    suspend fun setEnabled(enabled: Boolean, groupId: String) {
        val normalizedGroupId = AgentPreferenceKeys.normalizeGroupId(groupId)
        preferences.setEnabled(normalizedGroupId, enabled)
        if (_uiState.value.groupId != normalizedGroupId) return
        if (_uiState.value.isEnabled == enabled) return
        resetConnection(clearData = false)
        _uiState.update { it.copy(isEnabled = enabled) }
    }

    suspend fun updateEndpoint(
        rawUrl: String,
        groupId: String,
        peer: LocalNotes? = null,
    ): Boolean {
        if (!AgentPreferenceKeys.isValidEndpointInput(rawUrl)) {
            return false
        }
        val normalizedGroupId = AgentPreferenceKeys.normalizeGroupId(groupId)
        preferences.setEndpointUrl(normalizedGroupId, rawUrl)
        val resolved = preferences.endpointUrl(normalizedGroupId)
        if (_uiState.value.groupId != normalizedGroupId) return true

        val currentSigner = peer?.let { PeerAgentAuthSigner(it) } ?: synchronized(stateLock) { activeSigner }
        val endpointChanged = synchronized(stateLock) {
            val changed = activeEndpoint != resolved
            if (changed) {
                activeEndpoint = resolved
                if (currentSigner != null) {
                    activeBackend = backendFactory(resolved, currentSigner)
                }
            }
            changed
        }
        if (endpointChanged) {
            resetConnection(clearData = false)
            _uiState.update { it.copy(endpointUrl = resolved) }
        }
        return true
    }

    fun clearSendError() {
        _uiState.update { it.copy(sendErrorMessage = null) }
    }

    suspend fun refreshSessions() {
        val snapshot = _uiState.value
        val groupId = snapshot.groupId ?: return
        val backend = backendIfEnabled ?: return
        val refreshId = UUID.randomUUID().toString()
        synchronized(stateLock) {
            sessionRefreshId = refreshId
        }
        _uiState.update { it.copy(isLoadingSessions = true) }

        try {
            val status = backend.fetchStatus(groupId)
            if (!isCurrentRefresh(refreshId)) return

            if (status.available) {
                val list = backend.listSessions(groupId)
                if (!isCurrentRefresh(refreshId)) return
                val sorted = list.sortedByDescending { it.updatedAtMs }
                _uiState.update { current ->
                    current.copy(
                        sessions = sorted,
                        isPaused = status.paused,
                        isOffline = false,
                        unavailabilityMessage = null,
                        hasCheckedConnection = true,
                    )
                }
                saveCacheImmediate()
            } else {
                _uiState.update { current ->
                    current.copy(
                        isPaused = status.paused,
                        isOffline = false,
                        unavailabilityMessage = AgentClientError.GroupNotConfigured.userMessage,
                        hasCheckedConnection = true,
                    )
                }
            }
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (!isCurrentRefresh(refreshId)) return
            applyClientErrorForRefresh(err)
        } catch (_: IOException) {
            if (!isCurrentRefresh(refreshId)) return
            applyClientErrorForRefresh(
                AgentClientError.Offline("Can\u2019t reach the household agent right now.")
            )
        } catch (_: Throwable) {
            if (!isCurrentRefresh(refreshId)) return
            _uiState.update {
                it.copy(
                    isPaused = false,
                    isOffline = false,
                    hasCheckedConnection = false,
                    unavailabilityMessage = "Couldn\u2019t check whether the household agent is available.",
                )
            }
        } finally {
            synchronized(stateLock) {
                if (sessionRefreshId == refreshId) {
                    sessionRefreshId = null
                    _uiState.update { it.copy(isLoadingSessions = false) }
                }
            }
        }
    }

    suspend fun createSession(title: String? = null): AgentSessionSummary? {
        val groupId = _uiState.value.groupId ?: return null
        val backend = backendIfEnabled ?: return null
        val connId = synchronized(stateLock) { connectionId }
        return try {
            val created = backend.createSession(groupId, title)
            if (!isCurrentConnection(connId)) return null
            upsertSession(created)
            _uiState.update { it.copy(isOffline = false, isPaused = false, unavailabilityMessage = null) }
            saveCacheImmediate()
            created
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (isCurrentConnection(connId)) {
                handleClientError(err)
                _uiState.update { it.copy(sendErrorMessage = err.userMessage) }
            }
            null
        } catch (_: Throwable) {
            if (isCurrentConnection(connId)) {
                _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t create a new session.") }
            }
            null
        }
    }

    suspend fun openSession(sessionId: String) {
        val groupId = _uiState.value.groupId ?: return
        val backend = backendIfEnabled ?: return
        val connId = synchronized(stateLock) { connectionId }

        try {
            val detail = backend.fetchSessionDetail(groupId, sessionId)
            if (!isCurrentConnection(connId)) return

            upsertSession(detail.session)
            val isActivelyStreaming = sessionId in _uiState.value.streamingSessionIds
            val existingCount = _uiState.value.transcripts[sessionId]?.size ?: 0
            if (!isActivelyStreaming || detail.transcript.size >= existingCount) {
                _uiState.update { current ->
                    current.copy(transcripts = current.transcripts + (sessionId to detail.transcript))
                }
            }
            synchronized(stateLock) {
                val prev = lastEventSeqBySession[sessionId] ?: 0
                lastEventSeqBySession[sessionId] = maxOf(prev, detail.lastEventSeq)
            }
            _uiState.update { it.copy(isOffline = false) }
            saveCacheImmediate()

            if (detail.session.status == AgentSessionStatus.RUNNING && !isActivelyStreaming) {
                startStream(sessionId)
            }
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (!isCurrentConnection(connId)) return
            handleClientError(err)
        } catch (_: IOException) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(isOffline = true) }
        } catch (_: Throwable) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t open this session.") }
        }
    }

    suspend fun sendPrompt(rawText: String, sessionId: String?): String? =
        sendPromptWithOutcome(rawText, sessionId).sessionId

    suspend fun sendPromptWithOutcome(rawText: String, sessionId: String?): AgentSendPromptOutcome {
        val text = rawText.trim()
        val groupId = _uiState.value.groupId ?: return AgentSendPromptOutcome(sessionId, succeeded = false)
        val backend = backendIfEnabled ?: return AgentSendPromptOutcome(sessionId, succeeded = false)
        if (text.isEmpty()) return AgentSendPromptOutcome(sessionId, succeeded = false)

        _uiState.update { it.copy(sendErrorMessage = null) }
        val connId = synchronized(stateLock) { connectionId }
        var targetId = sessionId

        try {
            if (targetId == null) {
                val created = backend.createSession(groupId, title = text.take(80))
                if (!isCurrentConnection(connId)) return AgentSendPromptOutcome(sessionId, succeeded = false)
                upsertSession(created)
                targetId = created.id
            }

            val activeId = targetId ?: return AgentSendPromptOutcome(null, succeeded = false)

            // If this is a cached session whose lastEventSeq hasn't been observed yet,
            // refresh its detail before sending so SSE resumes after prior turns instead of seq = 0.
            val needsSeqSeed = synchronized(stateLock) { lastEventSeqBySession[activeId] == null } &&
                _uiState.value.transcripts[activeId].orEmpty().isNotEmpty()
            if (needsSeqSeed) {
                try {
                    val detail = backend.fetchSessionDetail(groupId, activeId)
                    if (isCurrentConnection(connId)) {
                        upsertSession(detail.session)
                        val existingCount = _uiState.value.transcripts[activeId]?.size ?: 0
                        if (detail.transcript.size >= existingCount) {
                            _uiState.update { current ->
                                current.copy(transcripts = current.transcripts + (activeId to detail.transcript))
                            }
                        }
                        synchronized(stateLock) {
                            val prev = lastEventSeqBySession[activeId] ?: 0
                            lastEventSeqBySession[activeId] = maxOf(prev, detail.lastEventSeq)
                        }
                    }
                } catch (c: CancellationException) {
                    throw c
                } catch (_: Throwable) {
                    // Best-effort pre-seed; turnId-aware filtering still protects the stream.
                }
            }

            val clientMsgId = synchronized(stateLock) {
                val existing = pendingClientMessageBySession[activeId]
                if (existing != null && existing.text == text) {
                    existing.clientMessageId
                } else {
                    val fresh = UUID.randomUUID().toString()
                    pendingClientMessageBySession[activeId] = PendingClientMessage(text, fresh)
                    fresh
                }
            }

            val result = backend.sendMessage(
                groupId = groupId,
                sessionId = activeId,
                clientMessageId = clientMsgId,
                text = text,
            )
            if (!isCurrentConnection(connId)) return AgentSendPromptOutcome(sessionId, succeeded = false)

            synchronized(stateLock) {
                pendingClientMessageBySession.remove(activeId)
            }
            _uiState.update { it.copy(isOffline = false, isPaused = false) }

            if (!result.deduplicated) {
                val userItem = AgentTranscriptItem(
                    id = "user-${result.turnId}",
                    turnId = result.turnId,
                    role = AgentTranscriptItem.Role.USER,
                    text = text,
                    status = AgentTurnStatus.COMPLETED,
                )
                val assistantItem = AgentTranscriptItem(
                    id = "assistant-${result.turnId}",
                    turnId = result.turnId,
                    role = AgentTranscriptItem.Role.ASSISTANT,
                    text = "",
                    status = AgentTurnStatus.STREAMING,
                )
                _uiState.update { current ->
                    val updatedList = (current.transcripts[activeId].orEmpty()) + userItem + assistantItem
                    current.copy(transcripts = current.transcripts + (activeId to updatedList))
                }
            }

            markSessionStatus(activeId, AgentSessionStatus.RUNNING)
            startStream(activeId, expectedTurnId = result.turnId)
            saveCacheImmediate()
            return AgentSendPromptOutcome(activeId, succeeded = true)
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (!isCurrentConnection(connId)) return AgentSendPromptOutcome(sessionId, succeeded = false)
            handleClientError(err)
            _uiState.update { it.copy(sendErrorMessage = err.userMessage) }
            return AgentSendPromptOutcome(targetId, succeeded = false)
        } catch (_: IOException) {
            if (!isCurrentConnection(connId)) return AgentSendPromptOutcome(sessionId, succeeded = false)
            _uiState.update {
                it.copy(
                    isOffline = true,
                    sendErrorMessage = "Couldn\u2019t reach the household agent. Your message is kept below.",
                )
            }
            return AgentSendPromptOutcome(targetId, succeeded = false)
        } catch (_: Throwable) {
            if (!isCurrentConnection(connId)) return AgentSendPromptOutcome(sessionId, succeeded = false)
            _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t send your message. Try again.") }
            return AgentSendPromptOutcome(targetId, succeeded = false)
        }
    }

    suspend fun stop(sessionId: String) {
        val groupId = _uiState.value.groupId ?: return
        val backend = backendIfEnabled ?: return
        val connId = synchronized(stateLock) { connectionId }
        try {
            backend.stopTurn(groupId, sessionId)
        } catch (c: CancellationException) {
            throw c
        } catch (_: Throwable) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t stop the agent right now.") }
        }
    }

    suspend fun rename(sessionId: String, title: String) {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return
        val groupId = _uiState.value.groupId ?: return
        val backend = backendIfEnabled ?: return
        val connId = synchronized(stateLock) { connectionId }
        try {
            val updated = backend.renameSession(groupId, sessionId, trimmed)
            if (!isCurrentConnection(connId)) return
            upsertSession(updated)
            saveCacheImmediate()
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = err.userMessage) }
        } catch (_: Throwable) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t rename session.") }
        }
    }

    suspend fun delete(sessionId: String) {
        val groupId = _uiState.value.groupId ?: return
        val backend = backendIfEnabled ?: return
        val connId = synchronized(stateLock) { connectionId }
        stopStream(sessionId)
        try {
            backend.deleteSession(groupId, sessionId)
            if (!isCurrentConnection(connId)) return
            synchronized(stateLock) {
                lastEventSeqBySession.remove(sessionId)
                pendingClientMessageBySession.remove(sessionId)
            }
            _uiState.update { current ->
                current.copy(
                    sessions = current.sessions.filterNot { it.id == sessionId },
                    transcripts = current.transcripts - sessionId,
                )
            }
            saveCacheImmediate()
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = err.userMessage) }
        } catch (_: Throwable) {
            if (!isCurrentConnection(connId)) return
            _uiState.update { it.copy(sendErrorMessage = "Couldn\u2019t delete session.") }
        }
    }

    fun startStream(sessionId: String, expectedTurnId: String? = null) {
        val groupId = _uiState.value.groupId ?: return
        val backend = backendIfEnabled ?: return
        stopStream(sessionId)

        val streamToken = UUID.randomUUID().toString()
        val connId: String
        synchronized(stateLock) {
            connId = connectionId
            streamTokenBySession[sessionId] = streamToken
        }
        _uiState.update { it.copy(streamingSessionIds = it.streamingSessionIds + sessionId) }

        val job = scope.launch {
            var streamEndedWithTerminalEvent = false
            var fatalError: AgentClientError? = null
            val maxReconnectAttempts = 2

            for (attempt in 0..maxReconnectAttempts) {
                if (!isActive || !isCurrentConnection(connId)) break
                if (attempt > 0) {
                    delay(200L * attempt)
                }
                val afterSeq = synchronized(stateLock) { lastEventSeqBySession[sessionId] ?: 0 }
                var attemptError: Throwable? = null
                try {
                    backend.streamEvents(groupId, sessionId, afterSeq).collect { event ->
                        if (!isCurrentConnection(connId)) return@collect
                        _uiState.update { it.copy(isOffline = false) }
                        val terminated = applyStreamEvent(event, sessionId, expectedTurnId)
                        if (terminated) {
                            streamEndedWithTerminalEvent = true
                        }
                    }
                } catch (c: CancellationException) {
                    throw c
                } catch (t: Throwable) {
                    attemptError = t
                }

                if (streamEndedWithTerminalEvent || !isCurrentConnection(connId) || !isActive) {
                    break
                }
                if (attemptError is AgentClientError) {
                    when (attemptError) {
                        AgentClientError.Unauthorized,
                        AgentClientError.Paused,
                        AgentClientError.GroupNotConfigured,
                        AgentClientError.Unconfigured,
                        -> {
                            fatalError = attemptError
                            break
                        }
                        is AgentClientError.Offline,
                        is AgentClientError.ServerError,
                        -> Unit
                    }
                }
            }

            val stillOwnsToken = synchronized(stateLock) {
                if (streamTokenBySession[sessionId] == streamToken) {
                    streamTokenBySession.remove(sessionId)
                    streamJobs.remove(sessionId)
                    true
                } else {
                    false
                }
            }
            if (stillOwnsToken) {
                _uiState.update { it.copy(streamingSessionIds = it.streamingSessionIds - sessionId) }
            }

            if (isActive && isCurrentConnection(connId) && !streamEndedWithTerminalEvent) {
                val err = fatalError
                if (err != null) {
                    handleClientError(err)
                    return@launch
                }
                reconcileSessionAfterStreamDrop(groupId, sessionId, backend, connId)
            }
        }

        synchronized(stateLock) {
            if (streamTokenBySession[sessionId] == streamToken) {
                streamJobs[sessionId] = job
            } else {
                job.cancel()
            }
        }
    }

    private suspend fun reconcileSessionAfterStreamDrop(
        groupId: String,
        sessionId: String,
        backend: AgentBackend,
        connId: String,
    ) {
        try {
            val detail = backend.fetchSessionDetail(groupId, sessionId)
            if (!isCurrentConnection(connId)) return
            upsertSession(detail.session)
            if (detail.transcript.isNotEmpty()) {
                _uiState.update { current ->
                    current.copy(transcripts = current.transcripts + (sessionId to detail.transcript))
                }
            }
            synchronized(stateLock) {
                val prev = lastEventSeqBySession[sessionId] ?: 0
                lastEventSeqBySession[sessionId] = maxOf(prev, detail.lastEventSeq)
            }
            _uiState.update { it.copy(isOffline = false) }
            saveCacheImmediate()
        } catch (c: CancellationException) {
            throw c
        } catch (err: AgentClientError) {
            if (isCurrentConnection(connId)) {
                handleClientError(err)
            }
        } catch (_: IOException) {
            if (isCurrentConnection(connId)) {
                _uiState.update { it.copy(isOffline = true) }
            }
        } catch (_: Throwable) {
            // Non-network error during reconciliation; avoid falsely flagging offline.
        }
    }

    fun stopStream(sessionId: String) {
        val job: Job?
        synchronized(stateLock) {
            job = streamJobs.remove(sessionId)
            streamTokenBySession.remove(sessionId)
        }
        job?.cancel()
        _uiState.update { it.copy(streamingSessionIds = it.streamingSessionIds - sessionId) }
    }

    fun cancelAllStreams() {
        val jobs: List<Job>
        synchronized(stateLock) {
            jobs = streamJobs.values.toList()
            streamJobs.clear()
            streamTokenBySession.clear()
        }
        jobs.forEach { it.cancel() }
        _uiState.update { it.copy(streamingSessionIds = emptySet()) }
    }

    private fun applyStreamEvent(
        event: AgentStreamEvent,
        sessionId: String,
        expectedTurnId: String? = null,
    ): Boolean {
        synchronized(stateLock) {
            val prev = lastEventSeqBySession[sessionId] ?: 0
            lastEventSeqBySession[sessionId] = maxOf(prev, event.seq)
        }

        // Ignore replayed events belonging to already-terminal cached turns or prior turns
        // when we are explicitly streaming a newer expectedTurnId.
        val existingForTurn = _uiState.value.transcripts[sessionId].orEmpty().lastOrNull {
            it.role == AgentTranscriptItem.Role.ASSISTANT && it.turnId == event.turnId
        }
        val isAlreadyTerminalTurn = existingForTurn != null && existingForTurn.status != AgentTurnStatus.STREAMING
        if (isAlreadyTerminalTurn || (expectedTurnId != null && event.turnId != expectedTurnId)) {
            return false
        }

        _uiState.update { current ->
            val items = current.transcripts[sessionId].orEmpty().toMutableList()

            fun ensureAssistantIndex(turnId: String): Int {
                val existing = items.indexOfLast {
                    it.role == AgentTranscriptItem.Role.ASSISTANT && it.turnId == turnId
                }
                if (existing >= 0) return existing
                items.add(
                    AgentTranscriptItem(
                        id = "assistant-$turnId",
                        turnId = turnId,
                        role = AgentTranscriptItem.Role.ASSISTANT,
                        text = "",
                        status = AgentTurnStatus.STREAMING,
                    )
                )
                return items.lastIndex
            }

            var nextSessions = current.sessions
            when (event) {
                is AgentStreamEvent.TurnStarted -> {
                    ensureAssistantIndex(event.turnId)
                    nextSessions = updatedSessionList(nextSessions, sessionId, AgentSessionStatus.RUNNING)
                }
                is AgentStreamEvent.TextDelta -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    val cur = items[idx]
                    items[idx] = cur.copy(
                        text = cur.text + event.delta,
                        status = AgentTurnStatus.STREAMING,
                    )
                }
                is AgentStreamEvent.Activity -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    val cur = items[idx]
                    val activities = cur.activities.toMutableList()
                    val existingActIdx = activities.indexOfFirst { it.id == event.item.id }
                    if (existingActIdx >= 0) {
                        activities[existingActIdx] = event.item
                    } else {
                        activities.add(event.item)
                    }
                    items[idx] = cur.copy(activities = activities)
                }
                is AgentStreamEvent.NoteLink -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    val cur = items[idx]
                    if (event.path !in cur.editedPaths) {
                        items[idx] = cur.copy(editedPaths = cur.editedPaths + event.path)
                    }
                }
                is AgentStreamEvent.TurnCompleted -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    val cur = items[idx]
                    val mergedPaths = (cur.editedPaths + event.editedPaths).distinct()
                    items[idx] = cur.copy(
                        status = AgentTurnStatus.COMPLETED,
                        editedPaths = mergedPaths,
                    )
                    nextSessions = updatedSessionList(
                        sessions = nextSessions,
                        sessionId = sessionId,
                        status = AgentSessionStatus.IDLE,
                        title = event.title,
                        preview = items[idx].text,
                    )
                }
                is AgentStreamEvent.TurnStopped -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    items[idx] = items[idx].copy(status = AgentTurnStatus.STOPPED)
                    nextSessions = updatedSessionList(nextSessions, sessionId, AgentSessionStatus.IDLE)
                }
                is AgentStreamEvent.TurnFailed -> {
                    val idx = ensureAssistantIndex(event.turnId)
                    val cur = items[idx]
                    items[idx] = cur.copy(
                        status = AgentTurnStatus.FAILED,
                        text = cur.text.ifEmpty { event.message },
                    )
                    nextSessions = updatedSessionList(nextSessions, sessionId, AgentSessionStatus.ERROR)
                }
            }

            current.copy(
                sessions = nextSessions,
                transcripts = current.transcripts + (sessionId to items),
            )
        }

        return when (event) {
            is AgentStreamEvent.TextDelta -> {
                scheduleDebouncedCacheSave()
                false
            }
            is AgentStreamEvent.TurnCompleted,
            is AgentStreamEvent.TurnStopped,
            is AgentStreamEvent.TurnFailed,
            -> {
                stopStream(sessionId)
                saveCacheImmediate()
                true
            }
            else -> {
                saveCacheImmediate()
                false
            }
        }
    }

    private fun applyClientErrorForRefresh(err: AgentClientError) {
        when (err) {
            AgentClientError.Paused -> _uiState.update {
                it.copy(
                    isPaused = true,
                    isOffline = false,
                    hasCheckedConnection = true,
                    unavailabilityMessage = null,
                )
            }
            is AgentClientError.Offline -> _uiState.update {
                it.copy(
                    isPaused = false,
                    isOffline = true,
                    hasCheckedConnection = false,
                    unavailabilityMessage = if (it.sessions.isEmpty()) err.userMessage else null,
                )
            }
            AgentClientError.Unauthorized,
            AgentClientError.GroupNotConfigured,
            AgentClientError.Unconfigured,
            is AgentClientError.ServerError,
            -> _uiState.update {
                it.copy(
                    isPaused = false,
                    isOffline = false,
                    hasCheckedConnection = false,
                    unavailabilityMessage = err.userMessage,
                )
            }
        }
    }

    private fun handleClientError(err: AgentClientError) {
        when (err) {
            AgentClientError.Paused -> _uiState.update { it.copy(isPaused = true) }
            AgentClientError.GroupNotConfigured,
            AgentClientError.Unconfigured,
            AgentClientError.Unauthorized,
            -> _uiState.update { it.copy(unavailabilityMessage = err.userMessage) }
            is AgentClientError.Offline -> _uiState.update { it.copy(isOffline = true) }
            is AgentClientError.ServerError -> Unit
        }
    }

    private fun upsertSession(summary: AgentSessionSummary) {
        _uiState.update { current ->
            val list = current.sessions.toMutableList()
            val idx = list.indexOfFirst { it.id == summary.id }
            if (idx >= 0) {
                list[idx] = summary
            } else {
                list.add(0, summary)
            }
            current.copy(sessions = list.sortedByDescending { it.updatedAtMs })
        }
    }

    private fun markSessionStatus(
        sessionId: String,
        status: AgentSessionStatus,
        title: String? = null,
        preview: String? = null,
    ) {
        _uiState.update { current ->
            current.copy(
                sessions = updatedSessionList(current.sessions, sessionId, status, title, preview)
            )
        }
    }

    private fun updatedSessionList(
        sessions: List<AgentSessionSummary>,
        sessionId: String,
        status: AgentSessionStatus,
        title: String? = null,
        preview: String? = null,
    ): List<AgentSessionSummary> {
        val idx = sessions.indexOfFirst { it.id == sessionId }
        if (idx < 0) return sessions
        val cur = sessions[idx]
        val nextTitle = title?.trim()?.takeIf { it.isNotEmpty() } ?: cur.title
        val nextPreview = preview?.trim()?.takeIf { it.isNotEmpty() }?.take(140) ?: cur.lastMessagePreview
        val updated = cur.copy(
            title = nextTitle,
            status = status,
            lastMessagePreview = nextPreview,
            updatedAtMs = System.currentTimeMillis(),
        )
        return sessions.toMutableList().apply { this[idx] = updated }.sortedByDescending { it.updatedAtMs }
    }

    private fun resetConnection(clearData: Boolean) {
        synchronized(stateLock) {
            connectionId = UUID.randomUUID().toString()
            sessionRefreshId = null
            pendingCacheSaveJob?.cancel()
            pendingCacheSaveJob = null
            if (clearData) {
                lastEventSeqBySession.clear()
                pendingClientMessageBySession.clear()
            }
        }
        cancelAllStreams()
        _uiState.update { current ->
            current.copy(
                isLoadingSessions = false,
                hasCheckedConnection = false,
                unavailabilityMessage = null,
                sendErrorMessage = null,
                isOffline = false,
                isPaused = false,
                sessions = if (clearData) emptyList() else current.sessions,
                transcripts = if (clearData) emptyMap() else current.transcripts,
            )
        }
    }

    private fun isCurrentConnection(connId: String): Boolean =
        synchronized(stateLock) { connectionId == connId }

    private fun isCurrentRefresh(refreshId: String): Boolean =
        synchronized(stateLock) { sessionRefreshId == refreshId }

    private fun resolveCacheFile(groupId: String, cacheDirectory: File?): File? {
        val baseDir = when {
            cacheDirectory != null -> {
                if (cacheDirectory.name == "agent-cache") cacheDirectory else File(cacheDirectory, "agent-cache")
            }
            context != null -> {
                val safeId = groupId.lowercase(Locale.ROOT).replace(Regex("[^a-z0-9-]"), "")
                File(File(File(File(context.filesDir, "spiti"), "groups"), safeId), "agent-cache")
            }
            else -> return null
        }
        return File(baseDir, "agent-cache.json")
    }

    private fun resolveSeqCacheFile(cacheFile: File): File =
        File(cacheFile.parentFile, "agent-cache-seq.json")

    private suspend fun loadCache(expectedGroupId: String) {
        val file = synchronized(stateLock) { activeCacheFile } ?: return
        val seqFile = resolveSeqCacheFile(file)
        val (payload, seqPayload) = withContext(Dispatchers.IO) {
            val main = if (file.exists()) {
                runCatching {
                    cacheJson.decodeFromString(AgentCachePayload.serializer(), file.readText(StandardCharsets.UTF_8))
                }.getOrNull()
            } else {
                null
            }
            val seqs = if (seqFile.exists()) {
                runCatching {
                    cacheJson.decodeFromString(AgentSeqCachePayload.serializer(), seqFile.readText(StandardCharsets.UTF_8))
                }.getOrNull()
            } else {
                null
            }
            main to seqs
        }
        if (seqPayload != null && seqPayload.groupID.equals(expectedGroupId, ignoreCase = true)) {
            synchronized(stateLock) {
                for ((sid, seq) in seqPayload.lastEventSeqBySession) {
                    val prev = lastEventSeqBySession[sid] ?: 0
                    lastEventSeqBySession[sid] = maxOf(prev, seq)
                }
            }
        }
        if (payload == null || !payload.groupID.equals(expectedGroupId, ignoreCase = true)) return
        _uiState.update { current ->
            if (current.groupId != expectedGroupId) return@update current
            current.copy(
                sessions = payload.sessions.sortedByDescending { it.updatedAtMs },
                transcripts = payload.transcripts,
            )
        }
    }

    private fun scheduleDebouncedCacheSave() {
        synchronized(stateLock) {
            if (pendingCacheSaveJob?.isActive == true) return
            pendingCacheSaveJob = scope.launch {
                delay(400)
                synchronized(stateLock) {
                    pendingCacheSaveJob = null
                }
                saveCacheImmediate()
            }
        }
    }

    private fun saveCacheImmediate() {
        val file: File
        val seqSnapshot: Map<String, Int>
        synchronized(stateLock) {
            pendingCacheSaveJob?.cancel()
            pendingCacheSaveJob = null
            file = activeCacheFile ?: return
            seqSnapshot = lastEventSeqBySession.toMap()
        }
        val state = _uiState.value
        val groupId = state.groupId ?: return
        val payload = AgentCachePayload(
            groupID = groupId,
            sessions = state.sessions,
            transcripts = state.transcripts,
        )
        val seqFile = resolveSeqCacheFile(file)
        val seqPayload = AgentSeqCachePayload(
            groupID = groupId,
            lastEventSeqBySession = seqSnapshot,
        )
        scope.launch(Dispatchers.IO) {
            runCatching {
                file.parentFile?.mkdirs()
                val encoded = cacheJson.encodeToString(AgentCachePayload.serializer(), payload)
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(encoded, StandardCharsets.UTF_8)
                if (!tmp.renameTo(file)) {
                    file.writeText(encoded, StandardCharsets.UTF_8)
                    tmp.delete()
                }
                val encodedSeq = cacheJson.encodeToString(AgentSeqCachePayload.serializer(), seqPayload)
                val seqTmp = File(seqFile.parentFile, "${seqFile.name}.tmp")
                seqTmp.writeText(encodedSeq, StandardCharsets.UTF_8)
                if (!seqTmp.renameTo(seqFile)) {
                    seqFile.writeText(encodedSeq, StandardCharsets.UTF_8)
                    seqTmp.delete()
                }
            }
        }
    }

    companion object {
        private val cacheJson = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }
    }
}
