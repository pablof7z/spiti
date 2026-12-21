package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertySchema
import io.f7z.spiti.domain.markdown.PropertyType

data class ObservedProperty(val raw: String, val type: PropertyType)

data class NotePresenceSummary(
    val activeCount: Int = 0,
    val lastSeenMs: Long? = null,
    val activeNames: List<String> = emptyList(),
    val activePropertyValue: String? = null,
)

class WorkspaceItemMetadata(
    presenceByPath: Map<String, NotePresenceSummary>,
    private val metadata: PathMetadataStore,
    private val resolvedPropertiesByPath: Map<String, Map<String, ObservedProperty>> = emptyMap(),
) {
    private val presenceByPath = presenceByPath.mapKeys { (path, _) -> WorkspacePath.presenceKey(path) }

    fun presenceFor(path: String): NotePresenceSummary? = presenceByPath[WorkspacePath.presenceKey(path)]

    fun computedProperties(path: String): Map<String, String> = metadata.computedProperties(path)

    fun resolvedProperties(path: String): Map<String, ObservedProperty>? {
        val properties = resolvedPropertiesByPath[path] ?: return null
        val active = presenceFor(path)?.activePropertyValue
        return when {
            active != null -> properties + ("active_presence" to ObservedProperty(active, PropertyType.STRING))
            "active_presence" in properties -> properties - "active_presence"
            else -> properties
        }
    }

    fun propertyValue(path: String, key: String, frontmatter: Map<String, String>): String? {
        val resolved = resolvedProperties(path)
        return if (resolved != null) resolved[PropertySchema.normalizeKey(key)]?.raw
        else PropertySchema.valueFromFields(key, frontmatter) { computedProperties(path) }
    }

    fun propertyType(path: String, key: String): PropertyType? =
        resolvedProperties(path)?.get(PropertySchema.normalizeKey(key))?.type
}
