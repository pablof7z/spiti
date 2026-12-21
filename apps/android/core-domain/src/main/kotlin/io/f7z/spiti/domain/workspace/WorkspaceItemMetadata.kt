package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.PropertySchema

data class NotePresenceSummary(
    val activeCount: Int = 0,
    val lastSeenMs: Long? = null,
    val activeNames: List<String> = emptyList(),
)

class WorkspaceItemMetadata(
    presenceByPath: Map<String, NotePresenceSummary>,
    private val metadata: PathMetadataStore,
) {
    private val presenceByPath = presenceByPath.mapKeys { (path, _) -> WorkspacePath.presenceKey(path) }

    fun presenceFor(path: String): NotePresenceSummary? = presenceByPath[WorkspacePath.presenceKey(path)]

    fun computedProperties(path: String): Map<String, String> = metadata.computedProperties(path)

    fun propertyValue(path: String, key: String, frontmatter: Map<String, String>): String? =
        PropertySchema.valueFromFields(key, frontmatter) { computedProperties(path) }
}
