package io.f7z.spiti.state

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.util.UUID

/** An editable preview with no reserved workspace path or published note. */
data class NewNoteDraft(
    val directory: String,
    val explicitPath: String? = null,
    val fallbackSlug: String = "note",
    val initialMarkdown: String = "",
    val displayTitle: String = "New Note",
    val id: String = UUID.randomUUID().toString(),
) {
    val previewPath: String
        get() = explicitPath ?: listOf(directory, "$fallbackSlug.md").filter(String::isNotEmpty).joinToString("/")

    fun shouldCommit(markdown: String, force: Boolean): Boolean {
        val original = NoteDocument(initialMarkdown)
        val current = NoteDocument(markdown)
        if (original.propertiesSource != current.propertiesSource) return true
        val originalBody = comparableBody(original.body)
        val currentBody = comparableBody(current.body)
        if (originalBody == currentBody) return false
        return force || explicitPath != null || originalBody.isNotEmpty() ||
            '\n' in currentBody || extractedTitle(currentBody).length >= 2
    }

    fun shouldSaveImmediately(markdown: String): Boolean =
        comparableBody(NoteDocument(initialMarkdown).body).isEmpty() &&
            '\n' in comparableBody(NoteDocument(markdown).body)

    fun slugFor(markdown: String): String {
        val initialTitle = extractedTitle(NoteDocument(initialMarkdown).body)
        val currentTitle = extractedTitle(NoteDocument(markdown).body)
        return if (explicitPath == null && currentTitle.isNotEmpty() && currentTitle != initialTitle) {
            WorkspacePath.slugify(currentTitle).ifEmpty { fallbackSlug }
        } else fallbackSlug
    }

    companion object {
        fun forPath(path: String): NewNoteDraft {
            val directory = WorkspacePath.parentDirectory(path)
            val stem = if (WorkspacePath.isReadme(path)) directory.substringAfterLast('/') else WorkspacePath.fileStem(path)
            val title = stem.replace('-', ' ').replace('_', ' ').trim()
            return NewNoteDraft(
                directory = directory,
                explicitPath = path,
                fallbackSlug = WorkspacePath.slugify(title).ifEmpty { "note" },
                initialMarkdown = if (title.isEmpty()) "" else "# $title\n",
                displayTitle = title.ifEmpty { "New Note" },
            )
        }

        private fun comparableBody(body: String): String = body.trim().takeUnless { it == "#" }.orEmpty()

        private fun extractedTitle(body: String): String = NoteDocument(body).title?.trim()?.takeIf(String::isNotEmpty)
            ?: body.lineSequence().map(String::trim).firstOrNull { it.isNotEmpty() && it != "#" }.orEmpty()

        internal fun withCreationMetadata(markdown: String, createdAt: Instant?, creator: String?): String {
            var source = markdown
            if (createdAt != null && NoteDocument(source).createdAt == null) {
                source = runCatching { NoteDocument(source).settingCreatedAt(createdAt) }.getOrDefault(source)
            }
            if (creator != null && NoteDocument(source).createdBy == null) {
                source = runCatching { NoteDocument(source).settingPerson(NoteDocument.PersonField.CREATED_BY, creator) }
                    .getOrDefault(source)
            }
            return source
        }
    }
}
