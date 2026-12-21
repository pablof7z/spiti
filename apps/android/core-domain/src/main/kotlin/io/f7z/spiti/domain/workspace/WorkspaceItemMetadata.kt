package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertyType

data class ObservedProperty(val raw: String, val type: PropertyType) {
    companion object {
        internal fun draft(fields: Map<String, String>, registry: PropertyRegistry = PropertyRegistry.EMPTY): Map<String, ObservedProperty> =
            fields.filterKeys { !PropertySchema.isPluginComputedKey(it) }
                .mapKeys { (key, _) -> PropertySchema.normalizeKey(key) }
                .mapValues { (key, raw) -> ObservedProperty(raw, registry.resolvedType(key, raw)) }
    }
}

data class NotePresenceSummary(
    val activeCount: Int = 0,
    val lastSeenMs: Long? = null,
    val activeNames: List<String> = emptyList(),
    val activeProperty: ObservedProperty? = null,
)

class WorkspaceItemMetadata(
    presenceByPath: Map<String, NotePresenceSummary>,
    private val resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
) {
    private val presenceByPath = presenceByPath.mapKeys { (path, _) -> WorkspacePath.presenceKey(path) }

    fun presenceFor(path: String): NotePresenceSummary? = presenceByPath[WorkspacePath.presenceKey(path)]

    fun resolvedProperties(path: String): Map<String, ObservedProperty>? {
        val properties = resolvedPropertiesByPath[path] ?: return null
        val presence = presenceFor(path) ?: return properties
        val active = presence.activeProperty
        return when {
            active != null -> properties + (ACTIVE_PROPERTY_KEY to active)
            ACTIVE_PROPERTY_KEY in properties -> properties - ACTIVE_PROPERTY_KEY
            else -> properties
        }
    }

    companion object {
        private val ACTIVE_PROPERTY_KEY = PropertySchema.normalizeKey("active_presence")
    }
}
