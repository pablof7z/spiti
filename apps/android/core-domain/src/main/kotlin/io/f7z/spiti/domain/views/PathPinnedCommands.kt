package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import java.util.Locale

@Serializable
data class PathPinnedCommand(
    val id: String = "",
    @SerialName("command_id") val commandId: String = "",
    val arguments: Map<String, String> = emptyMap(),
    val label: String? = null,
    val icon: String? = null,
    val order: Int = 0,
) {
    val disposition: OpenDisposition?
        get() = arguments[CommandParameterID.DISPOSITION]?.let(OpenDisposition::fromWireValue)

    val splitSize: SplitPaneSize?
        get() = arguments[CommandParameterID.SPLIT_SIZE]?.let(SplitPaneSize::parse)

    val isValid: Boolean
        get() {
            if (commandId.isBlank()) return false
            val rawDisp = arguments[CommandParameterID.DISPOSITION]
            if (rawDisp != null && OpenDisposition.fromWireValue(rawDisp) == null) return false
            val rawSize = arguments[CommandParameterID.SPLIT_SIZE]
            if (rawSize != null && SplitPaneSize.parse(rawSize) == null) return false
            return true
        }

    val displayLabel: String
        get() = label?.takeIf { it.isNotBlank() }
            ?: commandId.takeIf { it.isNotBlank() }
            ?: id
}

data class PinnedCommandPathIdentity(val authoredPath: String, val comparisonKey: String)

data class ResolvedPinnedCommand(
    val pin: PathPinnedCommand,
    val definedAt: PinnedCommandPathIdentity,
) {
    val id: String get() = "${definedAt.comparisonKey}::${pin.id.lowercase(Locale.ROOT)}"
}

object PathPinnedCommands {
    const val KEY = "pinned_commands"
    private val wire = Json(SettingsNode.settingsJson) {
        encodeDefaults = false
        coerceInputValues = false
    }
    private val knownKeys = setOf("id", "command_id", "arguments", "label", "icon", "order")
    private val ordering = compareBy<PathPinnedCommand> { it.order }
        .thenBy { it.displayLabel.lowercase(Locale.ROOT) }
        .thenBy { it.id.lowercase(Locale.ROOT) }

    fun fromNode(node: SettingsNode): List<PathPinnedCommand>? {
        val map = node.raw[KEY] as? JsonObject ?: return null
        val used = mutableSetOf<String>()
        return map.entries.sortedBy { it.key }.mapNotNull { (key, value) ->
            val decoded = runCatching { wire.decodeFromJsonElement<PathPinnedCommand>(value) }.getOrNull()
                ?.takeIf { it.isValid } ?: return@mapNotNull null
            val stableId = decoded.id.trim().ifEmpty { key.trim() }
            if (stableId.isEmpty() || !used.add(stableId.lowercase(Locale.ROOT))) return@mapNotNull null
            val cleanedArgs = decoded.arguments
                .mapNotNull { (k, v) ->
                    val ck = k.trim()
                    val cv = v.trim()
                    if (ck.isNotEmpty() && cv.isNotEmpty()) ck to cv else null
                }
                .toMap()
            decoded.copy(
                id = stableId,
                commandId = decoded.commandId.trim().lowercase(Locale.ROOT),
                arguments = cleanedArgs,
                label = decoded.label?.trim()?.takeIf { it.isNotEmpty() },
                icon = decoded.icon?.trim()?.takeIf { it.isNotEmpty() },
            )
        }.sortedWith(ordering)
    }

    private fun makeId(seed: String, used: Set<String>): String {
        val slug = WorkspacePath.slugify(seed).ifEmpty { "pin" }
        return generateSequence(1) { it + 1 }.map { if (it == 1) slug else "$slug-$it" }
            .first { it.lowercase(Locale.ROOT) !in used }
    }

    fun withPinnedCommands(node: SettingsNode, pins: List<PathPinnedCommand>): SettingsNode {
        val records = linkedMapOf<String, JsonObject>()
        val used = mutableSetOf<String>()
        pins.filter { it.isValid }.forEachIndexed { index, pin ->
            val id = pin.id.takeIf { it.isNotBlank() && it.lowercase(Locale.ROOT) !in used }
                ?: makeId(pin.displayLabel, used)
            used.add(id.lowercase(Locale.ROOT))
            val encoded = wire.encodeToJsonElement(pin.copy(id = "", order = index)) as JsonObject
            records[id] = encoded
        }
        return SettingsNode(if (records.isEmpty()) node.raw - KEY else node.raw + (KEY to JsonObject(records)))
    }

    fun definedShared(path: String, shared: Map<String, SettingsNode>): List<PathPinnedCommand> =
        LayeredSettingsResolver.explicitSharedValue(::fromNode, path, shared).orEmpty()

    fun updatedShared(
        pins: List<PathPinnedCommand>,
        target: SettingsPathTarget,
        shared: Map<String, SettingsNode>,
    ): Map<String, SettingsNode?> = LayeredSettingsResolver.updatedSharedDirectoryNodes(
        target = target,
        shared = shared,
        mutate = { withPinnedCommands(it, pins) },
        clearChild = { withPinnedCommands(it, emptyList()) },
        isSetInNode = { KEY in it.raw },
    )

    /**
     * Ancestor-merge by `pin.id` walking `chain` deepest-first (deepest definition wins).
     */
    fun resolve(
        chain: List<PinnedCommandPathIdentity>,
        shared: Map<String, SettingsNode>,
    ): List<ResolvedPinnedCommand> {
        if (chain.isEmpty()) return emptyList()
        val seen = mutableSetOf<String>()
        return buildList {
            for (ancestor in chain.asReversed()) {
                for (pin in definedShared(ancestor.authoredPath, shared)) {
                    if (seen.add(pin.id.lowercase(Locale.ROOT))) {
                        add(ResolvedPinnedCommand(pin, ancestor))
                    }
                }
            }
        }
    }
}
