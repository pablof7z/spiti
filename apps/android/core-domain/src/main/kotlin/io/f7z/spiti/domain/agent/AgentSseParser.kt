package io.f7z.spiti.domain.agent

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets
import java.util.UUID

/**
 * Stateful Server-Sent Events parser matching `apps/household-agent` and iOS `AgentSSEParser`.
 * Handles all 7 household agent event types (`turn_started`, `text_delta`, `activity`,
 * `note_link`, `turn_completed`, `turn_stopped`, `turn_failed`), `: keepalive` comments,
 * LF/CRLF line endings, raw byte streaming (preserving multi-byte UTF-8), and `lastEventSeq` tracking.
 */
class AgentSseParser {
    var lastEventSeq: Int = 0
        private set

    private var currentEvent: String = ""
    private val dataLines = mutableListOf<String>()
    private val lineBuffer = ByteArrayOutputStream()

    fun feedByte(byte: Byte): AgentStreamEvent? {
        if (byte == 0x0A.toByte()) {
            val line = lineBuffer.toString(StandardCharsets.UTF_8.name())
            lineBuffer.reset()
            return feedLine(line)
        }
        lineBuffer.write(byte.toInt() and 0xFF)
        return null
    }

    fun feedBytes(bytes: ByteArray): List<AgentStreamEvent> {
        val events = mutableListOf<AgentStreamEvent>()
        for (b in bytes) {
            feedByte(b)?.let { events.add(it) }
        }
        return events
    }

    fun finish(): AgentStreamEvent? {
        if (lineBuffer.size() > 0) {
            val line = lineBuffer.toString(StandardCharsets.UTF_8.name())
            lineBuffer.reset()
            feedLine(line)?.let { return it }
        }
        return feedLine("")
    }

    fun feedLine(rawLine: String): AgentStreamEvent? {
        val line = if (rawLine.endsWith("\r")) rawLine.dropLast(1) else rawLine
        if (line.isEmpty()) {
            val evtName = currentEvent
            val payload = if (dataLines.isEmpty()) "" else dataLines.joinToString("\n")
            currentEvent = ""
            dataLines.clear()
            if (evtName.isEmpty() || payload.isEmpty()) return null
            return decodeEvent(seq = lastEventSeq, name = evtName, jsonString = payload)
        }
        if (line.startsWith(":")) {
            return null
        }
        when {
            line.startsWith("id:") -> {
                val parsed = line.drop(3).trim().toIntOrNull()
                if (parsed != null) lastEventSeq = parsed
            }
            line.startsWith("event:") -> {
                currentEvent = line.drop(6).trim()
            }
            line.startsWith("data:") -> {
                val raw = line.drop(5)
                val trimmed = if (raw.startsWith(" ")) raw.drop(1) else raw
                dataLines.add(trimmed)
            }
        }
        return null
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        fun parseAll(rawStream: String): List<AgentStreamEvent> {
            val parser = AgentSseParser()
            val events = parser.feedBytes(rawStream.toByteArray(StandardCharsets.UTF_8)).toMutableList()
            parser.finish()?.let { events.add(it) }
            return events
        }

        fun decodeEvent(seq: Int, name: String, jsonString: String): AgentStreamEvent? {
            val obj = runCatching { json.parseToJsonElement(jsonString) as? JsonObject }.getOrNull()
                ?: return null
            val turnId = obj.stringOrNull("turn_id") ?: return null

            return when (name) {
                "turn_started" -> AgentStreamEvent.TurnStarted(seq = seq, turnId = turnId)

                "text_delta" -> {
                    val delta = obj.stringOrNull("delta") ?: return null
                    AgentStreamEvent.TextDelta(seq = seq, turnId = turnId, delta = delta)
                }

                "activity" -> {
                    val id = obj.stringOrNull("activity_id") ?: UUID.randomUUID().toString()
                    val kind = AgentActivityItem.Kind.fromRaw(obj.stringOrNull("kind"))
                    val label = obj.stringOrNull("label") ?: "Working\u2026"
                    val notePath = obj.stringOrNull("note_path")
                    val state = AgentActivityItem.State.fromRaw(obj.stringOrNull("state"))
                    AgentStreamEvent.Activity(
                        seq = seq,
                        turnId = turnId,
                        item = AgentActivityItem(
                            id = id,
                            kind = kind,
                            label = label,
                            notePath = notePath,
                            state = state
                        )
                    )
                }

                "note_link" -> {
                    val path = obj.stringOrNull("path") ?: return null
                    val action = obj.stringOrNull("action") ?: "edited"
                    AgentStreamEvent.NoteLink(seq = seq, turnId = turnId, path = path, action = action)
                }

                "turn_completed" -> {
                    val title = obj.stringOrNull("title")
                    val editedPaths = (obj["edited_paths"] as? JsonArray)
                        ?.mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.contentOrNull }
                        ?: emptyList()
                    AgentStreamEvent.TurnCompleted(
                        seq = seq,
                        turnId = turnId,
                        title = title,
                        editedPaths = editedPaths
                    )
                }

                "turn_stopped" -> AgentStreamEvent.TurnStopped(seq = seq, turnId = turnId)

                "turn_failed" -> {
                    val code = obj.stringOrNull("error_code") ?: "failed"
                    val message = obj.stringOrNull("message") ?: "Agent turn failed."
                    AgentStreamEvent.TurnFailed(
                        seq = seq,
                        turnId = turnId,
                        errorCode = code,
                        message = message
                    )
                }

                else -> null
            }
        }

        private fun JsonObject.stringOrNull(key: String): String? {
            val prim = this[key] as? JsonPrimitive ?: return null
            return if (prim.isString) prim.content else null
        }
    }
}
