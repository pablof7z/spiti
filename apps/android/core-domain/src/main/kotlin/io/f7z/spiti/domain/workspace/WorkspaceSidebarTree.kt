package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.ChecklistSegment
import io.f7z.spiti.domain.markdown.MarkdownBlock
import io.f7z.spiti.domain.markdown.MarkdownBlockKind
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.SegmentedDocumentCodec
import java.util.Locale

sealed class WorkspaceHierarchyTarget {
    data class Note(val path: String) : WorkspaceHierarchyTarget()
    data object ContactsRoot : WorkspaceHierarchyTarget()
}

data class WorkspaceHierarchyItem(
    val target: WorkspaceHierarchyTarget,
    val title: String,
    val systemImage: String,
    val icon: String?,
    val isCurrent: Boolean
) {
    val id: WorkspaceHierarchyTarget get() = target
}

data class WorkspaceNavigationHierarchy(
    val parents: List<WorkspaceHierarchyItem>,
    val siblings: List<WorkspaceHierarchyItem>
) {
    val showsSiblings: Boolean get() = siblings.any { !it.isCurrent }
    val isEmpty: Boolean get() = parents.isEmpty() && !showsSiblings
}

enum class WorkspaceSidebarIconKind(val systemImage: String) {
    FOLDER("folder"),
    CHECKLIST("checkmark.circle"),
    PHOTO("photo"),
    DOCUMENT("doc.text")
}

data class WorkspaceSidebarNode(
    val id: String,
    val title: String,
    val notePath: String,
    val childDirectory: String,
    val isDirectory: Boolean,
    val iconKind: WorkspaceSidebarIconKind,
    val icon: String?,
    val isInsideChecklist: Boolean = false,
    val children: List<WorkspaceSidebarNode>? = null
) {
    val systemImage: String get() = iconKind.systemImage

    val sidebarSystemImage: String?
        get() = if (isInsideChecklist) null else iconKind.systemImage

    val canonicalFilterPath: String
        get() {
            val dir = childDirectory.trim('/')
            if (dir.isNotEmpty()) return "/$dir"
            val stem = if (notePath.endsWith(".md")) notePath.dropLast(3) else notePath
            val cleaned = stem.trim('/')
            return if (cleaned.isEmpty()) "/" else "/$cleaned"
        }
}

enum class SidebarUnseenKind {
    NONE,
    DIRECT,
    DESCENDANT
}

object WorkspaceSidebarTree {
    private class FolderBucket(
        val segment: String,
        val fullDirPath: String
    ) {
        var readmeEntry: WorkspaceEntrySummary? = null
        val leafFiles = mutableListOf<WorkspaceEntrySummary>()
        val subfolders = mutableMapOf<String, FolderBucket>()
    }

    data class SidebarSignature(
        val title: String,
        val icon: String?,
        val isContact: Boolean,
        val leafIconKind: WorkspaceSidebarIconKind,
        val containerIconKind: WorkspaceSidebarIconKind,
        val checklistLinkedTargets: Set<String>,
        val hasChecklistItems: Boolean
    )

    private val inlineMarkdownLinkRegex = Regex("""\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)""")
    private val inlineBareFileLinkRegex = Regex("""(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()""", RegexOption.IGNORE_CASE)
    private val inlineImageRegex = Regex("""!\[[^\[\]\r\n]*\]\([^)\r\n]+\)""")

    fun unseenKindByNodeId(
        nodes: List<WorkspaceSidebarNode>,
        unseenPaths: Set<String>,
        expandedNodeIds: Set<String>
    ): Map<String, SidebarUnseenKind> {
        if (unseenPaths.isEmpty()) return emptyMap()
        val unseenLower = unseenPaths.map { it.lowercase(Locale.ROOT) }.toSet()
        val result = mutableMapOf<String, SidebarUnseenKind>()

        fun visit(node: WorkspaceSidebarNode): Boolean {
            val lowerNotePath = node.notePath.lowercase(Locale.ROOT)
            val isDirect = lowerNotePath in unseenLower

            var hasVisibleChildUnseen = false
            node.children?.forEach { child ->
                if (visit(child)) {
                    hasVisibleChildUnseen = true
                }
            }

            val prefix = node.childDirectory.trim('/').lowercase(Locale.ROOT)
            val hasDirectHiddenChildUnseen = if (prefix.isNotEmpty()) {
                val dirPrefix = "$prefix/"
                val visibleChildren = node.children.orEmpty()
                unseenLower.any { path ->
                    if (path == lowerNotePath || !path.startsWith(dirPrefix)) {
                        false
                    } else {
                        visibleChildren.none { child ->
                            val childNote = child.notePath.lowercase(Locale.ROOT)
                            if (path == childNote) {
                                true
                            } else {
                                val childDir = child.childDirectory.trim('/').lowercase(Locale.ROOT)
                                childDir.isNotEmpty() && path.startsWith("$childDir/")
                            }
                        }
                    }
                }
            } else {
                false
            }

            val hasAnyDescendantUnseen = hasVisibleChildUnseen || hasDirectHiddenChildUnseen
            if (isDirect) {
                result[node.id] = SidebarUnseenKind.DIRECT
            } else if (hasDirectHiddenChildUnseen || (hasAnyDescendantUnseen && node.id !in expandedNodeIds)) {
                result[node.id] = SidebarUnseenKind.DESCENDANT
            }
            return isDirect || hasAnyDescendantUnseen
        }

        nodes.forEach { visit(it) }
        return result
    }

    fun unseenSubtreePaths(
        node: WorkspaceSidebarNode,
        unseenPaths: Set<String>
    ): List<String> {
        if (unseenPaths.isEmpty()) return emptyList()
        val lowerNotePath = node.notePath.lowercase(Locale.ROOT)
        val prefix = node.childDirectory.trim('/').lowercase(Locale.ROOT)
        val dirPrefix = if (prefix.isEmpty()) null else "$prefix/"
        return unseenPaths.filter { raw ->
            val lower = raw.lowercase(Locale.ROOT)
            lower == lowerNotePath || (dirPrefix != null && lower.startsWith(dirPrefix))
        }.sorted()
    }

    fun sidebarSignature(path: String, markdown: String?): SidebarSignature {
        if (markdown == null) {
            return SidebarSignature(
                title = WorkspacePath.displayName(path),
                icon = null,
                isContact = false,
                leafIconKind = WorkspaceSidebarIconKind.DOCUMENT,
                containerIconKind = WorkspaceSidebarIconKind.FOLDER,
                checklistLinkedTargets = emptySet(),
                hasChecklistItems = false
            )
        }
        val doc = NoteDocument(markdown)
        val summary = DomainPlainSummary.summarize(doc.body)
        val title = if (summary.isUntitled) WorkspacePath.displayName(path) else summary.title
        val companionDir = if (WorkspacePath.isReadme(path)) {
            WorkspacePath.parentDirectory(path)
        } else {
            WorkspacePath.companionDirectory(path)
        }
        val links = checklistLinkedTargetPaths(markdown, fromPath = path, companionDirectory = companionDir)
        val blocks = MarkdownBlocks.parse(doc.body)
        val hasChecklist = blocks.any { it.isChecklist }
        return SidebarSignature(
            title = title,
            icon = doc.icon,
            isContact = doc.isContact,
            leafIconKind = classifyIcon(path, markdown, isDirectory = false, hasChildren = false),
            containerIconKind = classifyIcon(path, markdown, isDirectory = false, hasChildren = true),
            checklistLinkedTargets = links,
            hasChecklistItems = hasChecklist
        )
    }

    fun build(
        entries: List<WorkspaceEntrySummary>,
        textForPath: ((String) -> String)? = null
    ): List<WorkspaceSidebarNode> {
        val root = FolderBucket(segment = "", fullDirPath = "")
        val contactPaths = mutableSetOf<String>()

        for (entry in entries) {
            if (entry.isContact) {
                contactPaths.add(entry.path.lowercase(Locale.ROOT))
                continue
            }
            if (entry.path.equals(WorkspacePath.ROOT_README, ignoreCase = true)) continue

            val parts = entry.path.split('/').filter { it.isNotEmpty() }
            if (parts.isEmpty()) continue

            var current = root
            if (parts.size > 1) {
                for (segment in parts.dropLast(1)) {
                    val key = segment.lowercase(Locale.ROOT)
                    current = current.subfolders.getOrPut(key) {
                        val nextPath = if (current.fullDirPath.isEmpty()) segment else "${current.fullDirPath}/$segment"
                        FolderBucket(segment, nextPath)
                    }
                }
            }

            if (WorkspacePath.isReadme(entry.path)) {
                current.readmeEntry = entry
            } else {
                current.leafFiles.add(entry)
            }
        }

        val rootChecklistLinks = checklistLinkedTargetPaths(
            markdown = textForPath?.invoke(WorkspacePath.ROOT_README),
            fromPath = WorkspacePath.ROOT_README,
            companionDirectory = ""
        )
        return buildNodes(
            bucket = root,
            textForPath = textForPath,
            contactPaths = contactPaths,
            insideChecklist = false,
            parentChecklistLinks = rootChecklistLinks
        )
    }

    fun canMove(node: WorkspaceSidebarNode, toDirectory: String): Boolean {
        if (node.notePath.equals(WorkspacePath.ROOT_README, ignoreCase = true)) return false
        val destination = toDirectory.trim('/')
        val currentParent = if (node.isDirectory) {
            WorkspacePath.parentDirectory(node.childDirectory)
        } else {
            WorkspacePath.parentDirectory(node.notePath)
        }
        if (destination.equals(currentParent, ignoreCase = true)) return false
        val ownSubtree = node.childDirectory.trim('/')
        if (ownSubtree.isNotEmpty()) {
            if (destination.equals(ownSubtree, ignoreCase = true) ||
                destination.lowercase(Locale.ROOT).startsWith("${ownSubtree.lowercase(Locale.ROOT)}/")
            ) {
                return false
            }
        }
        return true
    }

    fun classifyIcon(
        path: String,
        markdown: String?,
        isDirectory: Boolean,
        hasChildren: Boolean,
        contactPaths: Set<String> = emptySet()
    ): WorkspaceSidebarIconKind {
        if (markdown == null) {
            return if (isDirectory) WorkspaceSidebarIconKind.FOLDER else WorkspaceSidebarIconKind.DOCUMENT
        }
        val body = NoteDocument(markdown).body
        val blocks = MarkdownBlocks.parse(body)

        var meaningfulCount = 0
        var checklistCount = 0
        var internalLinkCount = 0
        var imageCount = 0

        for (block in blocks) {
            if (block.kind is MarkdownBlockKind.Heading) continue
            val trimmed = block.rawText.trim()
            if (trimmed.isEmpty()) continue
            if (isTagOnlyLine(trimmed)) continue

            meaningfulCount++
            when {
                block.isChecklist -> checklistCount++
                isInternalNoteLinkBlock(block, path, contactPaths) -> internalLinkCount++
                isImageOnlyLine(trimmed) -> imageCount++
            }
        }

        if (meaningfulCount == 0) {
            return if (isDirectory || hasChildren) WorkspaceSidebarIconKind.FOLDER else WorkspaceSidebarIconKind.DOCUMENT
        }
        if (internalLinkCount > 0 &&
            internalLinkCount * 2 >= meaningfulCount &&
            (isDirectory || hasChildren || internalLinkCount >= 2)
        ) {
            return WorkspaceSidebarIconKind.FOLDER
        }
        if (checklistCount > 0 && checklistCount * 2 >= meaningfulCount) {
            return WorkspaceSidebarIconKind.CHECKLIST
        }
        if (imageCount > 0 && imageCount * 2 >= meaningfulCount) {
            return WorkspaceSidebarIconKind.PHOTO
        }
        return if (isDirectory) WorkspaceSidebarIconKind.FOLDER else WorkspaceSidebarIconKind.DOCUMENT
    }

    private fun isTagOnlyLine(trimmed: String): Boolean {
        val tokens = trimmed.split(Regex("""\s+""")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return false
        var hasTag = false
        for (token in tokens) {
            if (token.startsWith("#") && token.length > 1) {
                hasTag = true
            } else if (token == "·" || token == "•" || token == "," || token == "|") {
                continue
            } else {
                return false
            }
        }
        return hasTag
    }

    private fun isInternalNoteLinkBlock(
        block: MarkdownBlock,
        sourcePath: String,
        contactPaths: Set<String>
    ): Boolean {
        val target = block.linkTarget
        if (target != null && !block.isExternalLink) {
            val resolved = WorkspacePath.resolveLink(target, sourcePath)
            if (resolved != null && resolved.lowercase(Locale.ROOT) !in contactPaths) {
                return true
            }
        }
        val trimmed = block.displayText.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("![")) return false

        val ranges = mutableListOf<IntRange>()
        for (match in inlineMarkdownLinkRegex.findAll(trimmed)) {
            val linkTarget = match.groupValues[2]
            if (!WorkspacePath.isExternalURL(linkTarget)) {
                val resolved = WorkspacePath.resolveLink(linkTarget, sourcePath)
                if (resolved != null && resolved.lowercase(Locale.ROOT) !in contactPaths) {
                    ranges.add(match.range)
                }
            }
        }
        for (match in inlineBareFileLinkRegex.findAll(trimmed)) {
            val linkTarget = match.groupValues[1]
            val resolved = WorkspacePath.resolveLink(linkTarget, sourcePath)
            if (resolved != null && resolved.lowercase(Locale.ROOT) !in contactPaths) {
                ranges.add(match.range)
            }
        }
        if (ranges.isEmpty()) return false

        val sb = StringBuilder(trimmed)
        for (range in ranges.sortedByDescending { it.first }) {
            sb.delete(range.first, range.last + 1)
        }
        val remainder = sb.toString().trim { ch ->
            ch.isWhitespace() || ch in "·•,|/-"
        }
        return remainder.isEmpty()
    }

    private fun isImageOnlyLine(trimmed: String): Boolean {
        val matches = inlineImageRegex.findAll(trimmed).toList()
        if (matches.isEmpty()) return false
        val sb = StringBuilder(trimmed)
        for (match in matches.asReversed()) {
            sb.delete(match.range.first, match.range.last + 1)
        }
        return sb.toString().trim().isEmpty()
    }

    fun ancestorIds(forNotePath: String, nodes: List<WorkspaceSidebarNode>): Set<String> {
        val result = mutableSetOf<String>()
        collectAncestors(forNotePath, nodes, result)
        return result
    }

    fun ancestorIds(forFilterPaths: Set<String>, nodes: List<WorkspaceSidebarNode>): Set<String> {
        val normalizedSelected = forFilterPaths.map { normalizeFilterPath(it) }.toSet()
        if (normalizedSelected.isEmpty()) return emptySet()
        val result = mutableSetOf<String>()

        fun visit(list: List<WorkspaceSidebarNode>): Boolean {
            var foundAny = false
            for (node in list) {
                val selfMatches = normalizeFilterPath(node.canonicalFilterPath) in normalizedSelected
                val childMatches = node.children?.let { visit(it) } == true
                if (childMatches) result.add(node.id)
                if (selfMatches || childMatches) foundAny = true
            }
            return foundAny
        }

        visit(nodes)
        return result
    }

    fun filtered(
        nodes: List<WorkspaceSidebarNode>,
        matchingQuery: String
    ): Pair<List<WorkspaceSidebarNode>, Set<String>> {
        val trimmed = matchingQuery.trim()
        if (trimmed.isEmpty()) return nodes to emptySet()
        val typo = TypoQuery.parse(trimmed)
        val expanded = mutableSetOf<String>()

        fun prune(list: List<WorkspaceSidebarNode>): List<WorkspaceSidebarNode> {
            val out = mutableListOf<WorkspaceSidebarNode>()
            for (node in list) {
                val directMatch = node.title.contains(trimmed, ignoreCase = true) ||
                    node.canonicalFilterPath.contains(trimmed, ignoreCase = true) ||
                    (typo?.matches(node.title) == true)
                val prunedChildren = node.children?.let { prune(it) } ?: emptyList()
                if (directMatch) {
                    val keptChildren = if (prunedChildren.isEmpty()) node.children else prunedChildren
                    if (prunedChildren.isNotEmpty()) expanded.add(node.id)
                    out.add(node.copy(children = keptChildren))
                } else if (prunedChildren.isNotEmpty()) {
                    expanded.add(node.id)
                    out.add(node.copy(children = prunedChildren))
                }
            }
            return out
        }

        return prune(nodes) to expanded
    }

    fun normalizeFilterPath(raw: String): String {
        val trimmed = raw.trim().trim('/').lowercase(Locale.ROOT)
        val stem = if (trimmed.endsWith(".md")) trimmed.dropLast(3) else trimmed
        return if (stem.isEmpty()) "/" else "/$stem"
    }

    fun node(forNotePath: String, inNodes: List<WorkspaceSidebarNode>): WorkspaceSidebarNode? {
        for (n in inNodes) {
            if (n.notePath.equals(forNotePath, ignoreCase = true)) return n
            val childMatch = n.children?.let { node(forNotePath, it) }
            if (childMatch != null) return childMatch
        }
        return null
    }

    fun navigationHierarchy(
        forPath: String?,
        draftDirectory: String?,
        inIndex: WorkspaceIndex,
        textForPath: ((String) -> String)? = null,
        sidebarTree: List<WorkspaceSidebarNode>? = null
    ): WorkspaceNavigationHierarchy {
        if (forPath != null) {
            if (forPath.equals(WorkspacePath.ROOT_README, ignoreCase = true)) {
                return WorkspaceNavigationHierarchy(emptyList(), emptyList())
            }
            if (inIndex.isContact(forPath)) {
                val parent = WorkspaceHierarchyItem(
                    target = WorkspaceHierarchyTarget.ContactsRoot,
                    title = "Contacts",
                    systemImage = "person.crop.circle",
                    icon = null,
                    isCurrent = false
                )
                val siblings = inIndex.contacts.map { contact ->
                    WorkspaceHierarchyItem(
                        target = WorkspaceHierarchyTarget.Note(contact.path),
                        title = contact.title,
                        systemImage = "person",
                        icon = contact.icon,
                        isCurrent = contact.path.equals(forPath, ignoreCase = true)
                    )
                }
                return WorkspaceNavigationHierarchy(listOf(parent), siblings)
            }
        }

        val tree = sidebarTree ?: build(inIndex.entries, textForPath)

        fun makeItem(n: WorkspaceSidebarNode, currentPath: String?): WorkspaceHierarchyItem =
            WorkspaceHierarchyItem(
                target = WorkspaceHierarchyTarget.Note(n.notePath),
                title = n.title,
                systemImage = n.systemImage,
                icon = n.icon,
                isCurrent = currentPath?.let { n.notePath.equals(it, ignoreCase = true) } == true
            )

        if (forPath != null) {
            findNoteLocation(forPath, tree, emptyList())?.let { (ancestors, siblings) ->
                return WorkspaceNavigationHierarchy(
                    parents = ancestors.map { makeItem(it, null) },
                    siblings = siblings.map { makeItem(it, forPath) }
                )
            }
        }

        val fallbackDirectory = when {
            forPath != null && WorkspacePath.isReadme(forPath) ->
                WorkspacePath.parentDirectory(WorkspacePath.parentDirectory(forPath))
            forPath != null ->
                WorkspacePath.parentDirectory(forPath)
            else ->
                draftDirectory.orEmpty()
        }

        val normalizedDir = fallbackDirectory.trim('/')
        if (normalizedDir.isEmpty()) {
            return WorkspaceNavigationHierarchy(
                parents = emptyList(),
                siblings = tree.map { makeItem(it, forPath) }
            )
        }

        findDirectoryLocation(normalizedDir, tree, emptyList())?.let { (ancestorsInc, children) ->
            return WorkspaceNavigationHierarchy(
                parents = ancestorsInc.map { makeItem(it, null) },
                siblings = children.map { makeItem(it, forPath) }
            )
        }

        var deepestParents = emptyList<WorkspaceSidebarNode>()
        var prefix = ""
        for (segment in normalizedDir.split('/').filter { it.isNotEmpty() }) {
            prefix = if (prefix.isEmpty()) segment else "$prefix/$segment"
            findDirectoryLocation(prefix, tree, emptyList())?.let { (ancestorsInc, _) ->
                deepestParents = ancestorsInc
            }
        }
        return WorkspaceNavigationHierarchy(
            parents = deepestParents.map { makeItem(it, null) },
            siblings = emptyList()
        )
    }

    private fun findNoteLocation(
        targetPath: String,
        nodes: List<WorkspaceSidebarNode>,
        ancestors: List<WorkspaceSidebarNode>
    ): Pair<List<WorkspaceSidebarNode>, List<WorkspaceSidebarNode>>? {
        for (n in nodes) {
            if (n.notePath.equals(targetPath, ignoreCase = true)) {
                return ancestors to nodes
            }
            n.children?.let { children ->
                findNoteLocation(targetPath, children, ancestors + n)?.let { return it }
            }
        }
        return null
    }

    private fun findDirectoryLocation(
        targetDir: String,
        nodes: List<WorkspaceSidebarNode>,
        ancestors: List<WorkspaceSidebarNode>
    ): Pair<List<WorkspaceSidebarNode>, List<WorkspaceSidebarNode>>? {
        for (n in nodes) {
            if (n.childDirectory.equals(targetDir, ignoreCase = true)) {
                return (ancestors + n) to n.children.orEmpty()
            }
            n.children?.let { children ->
                findDirectoryLocation(targetDir, children, ancestors + n)?.let { return it }
            }
        }
        return null
    }

    private fun collectAncestors(
        targetPath: String,
        nodes: List<WorkspaceSidebarNode>,
        result: MutableSet<String>
    ): Boolean {
        for (n in nodes) {
            if (n.notePath.equals(targetPath, ignoreCase = true)) return true
            if (n.children != null && collectAncestors(targetPath, n.children, result)) {
                result.add(n.id)
                return true
            }
        }
        return false
    }

    private fun buildNodes(
        bucket: FolderBucket,
        textForPath: ((String) -> String)?,
        contactPaths: Set<String>,
        insideChecklist: Boolean,
        parentChecklistLinks: Set<String>
    ): List<WorkspaceSidebarNode> {
        val nodes = mutableListOf<WorkspaceSidebarNode>()
        val absorbedSubfolders = mutableSetOf<String>()

        for (leaf in bucket.leafFiles) {
            val stemKey = WorkspacePath.fileStem(leaf.path).lowercase(Locale.ROOT)
            val companion = bucket.subfolders[stemKey]
            val hasChildren = companion != null &&
                (companion.readmeEntry != null || companion.leafFiles.isNotEmpty() || companion.subfolders.isNotEmpty())
            val iconKind = classifyIcon(
                path = leaf.path,
                markdown = textForPath?.invoke(leaf.path),
                isDirectory = false,
                hasChildren = hasChildren,
                contactPaths = contactPaths
            )
            val childInsideChecklist = insideChecklist || (iconKind == WorkspaceSidebarIconKind.CHECKLIST)
            val childNodes = mutableListOf<WorkspaceSidebarNode>()

            if (companion != null) {
                absorbedSubfolders.add(stemKey)
                val nextParentChecklistLinks = checklistLinkedTargetPaths(
                    markdown = textForPath?.invoke(leaf.path),
                    fromPath = leaf.path,
                    companionDirectory = companion.fullDirPath
                )
                companion.readmeEntry?.let { extraReadme ->
                    val extraIcon = classifyIcon(
                        path = extraReadme.path,
                        markdown = textForPath?.invoke(extraReadme.path),
                        isDirectory = false,
                        hasChildren = false,
                        contactPaths = contactPaths
                    )
                    childNodes.add(
                        WorkspaceSidebarNode(
                            id = extraReadme.path,
                            title = extraReadme.title,
                            notePath = extraReadme.path,
                            childDirectory = companion.fullDirPath,
                            isDirectory = false,
                            iconKind = extraIcon,
                            icon = extraReadme.icon,
                            isInsideChecklist = childInsideChecklist,
                            children = null
                        )
                    )
                }
                childNodes.addAll(
                    buildNodes(
                        bucket = companion,
                        textForPath = textForPath,
                        contactPaths = contactPaths,
                        insideChecklist = childInsideChecklist,
                        parentChecklistLinks = nextParentChecklistLinks
                    )
                )
                childNodes.sortWith(nodeComparator)
            }

            if (shouldHideChecklistLeaf(
                    notePath = leaf.path,
                    hasVisibleChildren = childNodes.isNotEmpty(),
                    parentChecklistLinks = parentChecklistLinks,
                    markdown = textForPath?.invoke(leaf.path)
                )
            ) {
                continue
            }

            nodes.add(
                WorkspaceSidebarNode(
                    id = leaf.path,
                    title = leaf.title,
                    notePath = leaf.path,
                    childDirectory = WorkspacePath.companionDirectory(leaf.path),
                    isDirectory = false,
                    iconKind = iconKind,
                    icon = leaf.icon,
                    isInsideChecklist = insideChecklist,
                    children = if (childNodes.isEmpty()) null else childNodes
                )
            )
        }

        for ((key, subfolder) in bucket.subfolders) {
            if (key in absorbedSubfolders) continue
            val fallbackReadmePath = "${subfolder.fullDirPath}/README.md"
            val notePath = subfolder.readmeEntry?.path ?: fallbackReadmePath
            val title = subfolder.readmeEntry?.title ?: WorkspacePath.displayName(fallbackReadmePath)
            val nodeId = subfolder.readmeEntry?.path ?: "dir:${subfolder.fullDirPath}"
            val readmeMarkdown = subfolder.readmeEntry?.let { textForPath?.invoke(it.path) }
            val hasChildren = subfolder.leafFiles.isNotEmpty() || subfolder.subfolders.isNotEmpty()
            val iconKind = classifyIcon(
                path = notePath,
                markdown = readmeMarkdown,
                isDirectory = true,
                hasChildren = hasChildren,
                contactPaths = contactPaths
            )
            val childInsideChecklist = insideChecklist || (iconKind == WorkspaceSidebarIconKind.CHECKLIST)
            val subParentLinks = checklistLinkedTargetPaths(
                markdown = readmeMarkdown,
                fromPath = notePath,
                companionDirectory = subfolder.fullDirPath
            )
            val subChildren = buildNodes(
                bucket = subfolder,
                textForPath = textForPath,
                contactPaths = contactPaths,
                insideChecklist = childInsideChecklist,
                parentChecklistLinks = subParentLinks
            )
            nodes.add(
                WorkspaceSidebarNode(
                    id = nodeId,
                    title = title,
                    notePath = notePath,
                    childDirectory = subfolder.fullDirPath,
                    isDirectory = true,
                    iconKind = iconKind,
                    icon = subfolder.readmeEntry?.icon,
                    isInsideChecklist = insideChecklist,
                    children = if (subChildren.isEmpty()) null else subChildren
                )
            )
        }

        nodes.sortWith(nodeComparator)
        return nodes
    }

    private fun checklistLinkedTargetPaths(
        markdown: String?,
        fromPath: String,
        companionDirectory: String
    ): Set<String> {
        if (markdown.isNullOrEmpty()) return emptySet()
        val parsed = SegmentedDocumentCodec.parse(NoteDocument(markdown).body)
        val targets = mutableSetOf<String>()
        for (segment in parsed.segments) {
            if (segment !is ChecklistSegment) continue
            for (item in segment.items) {
                val rawTarget = item.linkTarget ?: continue
                if (rawTarget.isEmpty() || WorkspacePath.isExternalURL(rawTarget)) continue
                WorkspacePath.resolveLink(rawTarget, fromPath)?.let {
                    targets.add(it.lowercase(Locale.ROOT))
                }
                if (!rawTarget.contains('/') && companionDirectory.isNotEmpty()) {
                    val normalized = if (rawTarget.lowercase(Locale.ROOT).endsWith(".md")) rawTarget else "$rawTarget.md"
                    targets.add("$companionDirectory/$normalized".lowercase(Locale.ROOT))
                }
            }
        }
        return targets
    }

    private fun shouldHideChecklistLeaf(
        notePath: String,
        hasVisibleChildren: Boolean,
        parentChecklistLinks: Set<String>,
        markdown: String?
    ): Boolean {
        if (hasVisibleChildren || notePath.lowercase(Locale.ROOT) !in parentChecklistLinks) {
            return false
        }
        if (markdown.isNullOrEmpty()) return true
        val parsed = SegmentedDocumentCodec.parse(NoteDocument(markdown).body)
        return parsed.segments.none { it is ChecklistSegment && it.items.isNotEmpty() }
    }

    private val nodeComparator = Comparator<WorkspaceSidebarNode> { lhs, rhs ->
        val titleCmp = DomainCollator.compareStandard(lhs.title, rhs.title)
        if (titleCmp != 0) titleCmp else DomainCollator.compareCaseInsensitive(lhs.notePath, rhs.notePath)
    }
}
