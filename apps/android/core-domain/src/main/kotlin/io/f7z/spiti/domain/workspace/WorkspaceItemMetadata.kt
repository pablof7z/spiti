package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyRegistry
import io.f7z.spiti.domain.markdown.PropertyType

data class ObservedProperty(
    val raw: String,
    val type: PropertyType,
    val isPresence: Boolean = false,
    val isHistory: Boolean = false,
    val isPlugin: Boolean = false,
) {
    companion object {
        internal fun draft(fields: Map<String, String>, registry: PropertyRegistry = PropertyRegistry.EMPTY): Map<String, ObservedProperty> =
            fields.filterKeys { !PropertySchema.isPluginComputedKey(it) }
                .mapKeys { (key, _) -> PropertySchema.canonicalPropertyKey(key) }
                .mapValues { (key, raw) -> ObservedProperty(raw, registry.resolvedType(key, raw)) }
    }
}

data class NotePresenceSummary(
    val activeCount: Int = 0,
    val lastSeenMs: Long? = null,
    val activeNames: List<String> = emptyList(),
    val properties: Map<String, ObservedProperty> = emptyMap(),
)

class WorkspaceItemMetadata(
    presenceByPath: Map<String, NotePresenceSummary>?,
    private val resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
) {
    private val presenceByPath = presenceByPath?.mapKeys { (path, _) -> WorkspacePath.presenceKey(path) }

    fun presenceFor(path: String): NotePresenceSummary? = presenceByPath?.get(WorkspacePath.presenceKey(path))

    fun resolvedProperties(path: String): Map<String, ObservedProperty>? {
        val properties = resolvedPropertiesByPath[path] ?: return null
        if (presenceByPath == null) return properties
        return properties.filterValues { !it.isPresence } + presenceFor(path)?.properties.orEmpty()
    }
}
