package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.NoteDocument

data class WorkspaceScope(
    val rootPath: String,
    val companionDirectory: String = WorkspacePath.companionDirectory(rootPath),
) {
    val isHome: Boolean
        get() = rootPath.equals(WorkspacePath.ROOT_README, ignoreCase = true)

    fun contains(path: String): Boolean {
        if (isHome) return true
        val candidate = WorkspacePath.normalize(path) ?: path
        if (candidate.equals(rootPath, ignoreCase = true)) return true
        val dir = companionDirectory
        if (dir.isEmpty()) return true
        return candidate.lowercase().startsWith("${dir.lowercase()}/")
    }

    fun headerTitle(
        index: WorkspaceIndex,
        textForPath: (String) -> String
    ): Pair<String, Boolean> {
        val body = NoteDocument(textForPath(rootPath)).body
        val summary = DomainPlainSummary.summarize(body)
        if (isHome) {
            return (if (summary.isUntitled) "Home" else summary.title) to false
        }
        if (!summary.isUntitled) {
            return summary.title to false
        }
        val fallback = index.entry(forPath = rootPath)?.title ?: WorkspacePath.displayName(rootPath)
        return fallback to false
    }

    fun relativeBreadcrumb(forPath: String, inIndex: WorkspaceIndex): String? {
        val candidate = WorkspacePath.normalize(forPath) ?: forPath
        if (candidate.equals(rootPath, ignoreCase = true) ||
            candidate.equals(WorkspacePath.ROOT_README, ignoreCase = true)
        ) {
            return null
        }

        val parts = candidate.split('/').filter { it.isNotEmpty() }
        val dropCount = if (WorkspacePath.isReadme(candidate)) 2 else 1
        val ancestorSegments = if (parts.size > dropCount) parts.dropLast(dropCount) else emptyList()
        if (ancestorSegments.isEmpty()) return null

        val scopeSegments = if (isHome) {
            emptyList()
        } else {
            companionDirectory.split('/').filter { it.isNotEmpty() }
        }

        var prefixLength = 0
        if (scopeSegments.isNotEmpty() && ancestorSegments.size >= scopeSegments.size) {
            val matchesPrefix = scopeSegments.indices.all { i ->
                ancestorSegments[i].equals(scopeSegments[i], ignoreCase = true)
            }
            if (matchesPrefix) {
                prefixLength = scopeSegments.size
            }
        }

        if (prefixLength >= ancestorSegments.size) return null

        val titles = mutableListOf<String>()
        var runningPath = ""
        for ((idx, segment) in ancestorSegments.withIndex()) {
            runningPath = if (runningPath.isEmpty()) segment else "$runningPath/$segment"
            if (idx < prefixLength) continue
            val title = inIndex.entry("$runningPath.md")?.title
                ?: inIndex.entry(WorkspacePath.folderReadmePath(runningPath))?.title
                ?: WorkspacePath.displayName("$runningPath.md")
            titles.add(title)
        }
        return if (titles.isEmpty()) null else titles.joinToString(" \u203A ")
    }

    companion object {
        val home: WorkspaceScope = WorkspaceScope(WorkspacePath.ROOT_README)

        fun fromLogicalPath(path: String?, catalog: WorkspacePath.Catalog): WorkspaceScope? =
            when (path) {
                null, WorkspacePath.ROOT_LOGICAL_PATH -> home
                else -> catalog.resolveLogical(path)?.let { storagePath ->
                    WorkspaceScope(storagePath, catalog.companionDirectory(storagePath))
                }
            }

        fun logicalPathForSelection(storagePath: String?, catalog: WorkspacePath.Catalog): String? =
            storagePath?.takeIf(catalog::containsStorage)?.let(catalog::logicalPath)
                ?.takeUnless { it == WorkspacePath.ROOT_LOGICAL_PATH }

        fun create(rawRootPath: String): WorkspaceScope {
            val trimmed = rawRootPath.trim()
            val normalized = if (trimmed.isEmpty()) {
                WorkspacePath.ROOT_README
            } else {
                val n = WorkspacePath.normalize(trimmed)
                when {
                    n == null -> WorkspacePath.ROOT_README
                    n.equals(WorkspacePath.ROOT_README, ignoreCase = true) -> WorkspacePath.ROOT_README
                    else -> n
                }
            }
            return WorkspaceScope(normalized)
        }
    }
}
