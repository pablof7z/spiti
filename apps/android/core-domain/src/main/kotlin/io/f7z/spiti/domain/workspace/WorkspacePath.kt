package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.NoteDocument
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.text.Normalizer
import java.util.Locale

object WorkspacePath {
    const val ROOT_README = "README.md"
    const val ROOT_LOGICAL_PATH = "/"

    fun logicalDirectoryPath(relativeDirectory: String): String = "/${relativeDirectory.trim('/')}"

    private val externalSchemes: Set<String> = setOf(
        "http", "https", "mailto", "tel", "sms", "household-member", "spiti", "tts29"
    )
    private val illegalComponentChars: Set<Char> = setOf(
        '\\', '<', '>', ':', '"', '|', '?', '*'
    )
    private val reservedDeviceNames: Set<String> = setOf(
        "CON", "PRN", "AUX", "NUL"
    )
    private val reservedNumberSuffixes: Set<String> = setOf(
        "1", "2", "3", "4", "5", "6", "7", "8", "9", "\u00B9", "\u00B2", "\u00B3"
    )
    private val leadingIsoDatePattern = Regex("""^(\d{4}-\d{2}(?:-\d{2})?)(?:[-_]+(.*))?$""")
    private val diacriticMarkRegex = Regex("""\p{Mn}+""")

    private const val MAX_PATH_BYTES = 1024
    private const val MAX_COMPONENT_BYTES = 240

    fun normalize(input: String): String? {
        val trimmed = input.trimStart('/')
        val nfc = Normalizer.normalize(trimmed, Normalizer.Form.NFC)
        if (!isValidPortablePath(nfc)) return null
        val dot = nfc.lastIndexOf('.')
        if (dot < 0) return null
        val ext = nfc.substring(dot + 1)
        if (!ext.equals("md", ignoreCase = true)) return null
        return nfc
    }

    fun normalizeAsset(input: String): String? {
        val trimmed = input.trimStart('/')
        val nfc = Normalizer.normalize(trimmed, Normalizer.Form.NFC)
        if (!isValidPortablePath(nfc)) return null
        val dot = nfc.lastIndexOf('.')
        if (dot >= 0 && nfc.substring(dot + 1).equals("md", ignoreCase = true)) {
            return null
        }
        return nfc
    }

    private fun isValidPortablePath(path: String): Boolean {
        if (path.isEmpty()) return false
        if (path.toByteArray(StandardCharsets.UTF_8).size > MAX_PATH_BYTES) return false
        if (!Normalizer.isNormalized(path, Normalizer.Form.NFC)) return false
        val components = path.split('/')
        for (component in components) {
            if (component.isEmpty()) return false
            if (component.toByteArray(StandardCharsets.UTF_8).size > MAX_COMPONENT_BYTES) return false
            if (component.startsWith(".")) return false
            if (component.endsWith(".") || component.endsWith(" ")) return false
            for (ch in component) {
                if (Character.isISOControl(ch) || ch in illegalComponentChars) return false
            }
            if (isReservedDeviceName(component)) return false
        }
        return true
    }

    private fun isReservedDeviceName(component: String): Boolean {
        val stem = component.substringBefore('.').uppercase()
        if (stem in reservedDeviceNames) return true
        val number = when {
            stem.startsWith("COM") -> stem.removePrefix("COM")
            stem.startsWith("LPT") -> stem.removePrefix("LPT")
            else -> return false
        }
        return number in reservedNumberSuffixes
    }

    fun relativeAssetLink(assetPath: String, fromSourcePath: String): String {
        val normalizedAsset = normalizeAsset(assetPath) ?: assetPath.trimStart('/')
        return relativeLink(from = fromSourcePath, to = normalizedAsset)
    }

    fun isReadme(path: String): Boolean {
        val last = path.split('/').lastOrNull { it.isNotEmpty() } ?: path
        return last.equals("README.md", ignoreCase = true)
    }

    fun folderReadmePath(directory: String): String {
        val trimmed = directory.trim('/')
        return if (trimmed.isEmpty()) ROOT_README else "$trimmed/$ROOT_README"
    }

    fun stripMarkdownExtension(path: String): String =
        if (path.lowercase(Locale.ROOT).endsWith(".md")) path.dropLast(3) else path

    fun wikilinkTarget(relativeLink: String, targetPath: String): String =
        if (isReadme(targetPath)) relativeLink else stripMarkdownExtension(relativeLink)

    fun parentDirectory(path: String): String {
        val slash = path.lastIndexOf('/')
        return if (slash < 0) "" else path.substring(0, slash)
    }

    fun relocateNotePath(path: String, directory: String): String? {
        val source = normalize(path) ?: return null
        val folder = directory.trim('/')
        val filename = source.substringAfterLast('/')
        return normalize(if (folder.isEmpty()) filename else "$folder/$filename")
    }

    /**
     * Option A companion directory for child/unlinked files:
     * - `README.md` -> `""` (workspace root)
     * - `trips/README.md` -> `"trips"`
     * - `project1.md` -> `"project1"`
     * - `trips/athens.md` -> `"trips/athens"`
     */
    fun companionDirectory(path: String): String {
        if (isReadme(path)) {
            return parentDirectory(path)
        }
        if (path.lowercase().endsWith(".md")) {
            return path.dropLast(3)
        }
        return path
    }

    fun presenceKey(path: String): String =
        (normalize(path) ?: path).trim('/').lowercase(Locale.ROOT)

    fun isExternalURL(target: String): Boolean {
        val trimmed = target.trim()
        val colon = trimmed.indexOf(':')
        if (colon <= 0) return false
        val scheme = trimmed.substring(0, colon).lowercase()
        return scheme in externalSchemes
    }

    /** Existing paths in the shared logical namespace, including the two forms of a folder README. */
    class Catalog(paths: Iterable<String>) {
        data class Scope(val directory: String, val leaf: String, val ownerStoragePath: String?)

        private val storage = paths.associateBy { comparisonKey(it) }
        private val logical = storage.values.associateBy { comparisonKey(logicalPath(it)) }
        private val storageByStem by lazy {
            buildMap<String, String> {
                storage.values.forEach { path -> putIfAbsent(comparisonKey(fileStem(path)), path) }
            }
        }

        fun containsStorage(path: String): Boolean = comparisonKey(path) in storage

        fun isFolderReadme(path: String): Boolean =
            isReadme(path) && (path.equals(ROOT_README, ignoreCase = true) || !containsStorage("${parentDirectory(path)}.md"))

        fun logicalPath(path: String): String = when {
            isFolderReadme(path) -> "/${parentDirectory(path)}"
            else -> "/${path.dropLast(3)}"
        }

        fun companionDirectory(path: String): String = logicalPath(path).trimStart('/')

        fun resolveLogical(path: String): String? = logical[comparisonKey("/${path.trim('/')}")]

        fun resolveScope(path: String): Scope {
            val owner = resolveLogical(path)
            val directory = owner?.let(::companionDirectory) ?: path.trim('/')
            return Scope(directory, directory.substringAfterLast('/'), owner)
        }

        fun containsLogicalScope(path: String): Boolean {
            val relative = comparisonKey(path.trim('/'))
            return relative.isEmpty() || resolveLogical(path) != null ||
                storage.keys.any { it.startsWith("$relative/") }
        }

        fun resolveLink(rawTarget: String, fromSourcePath: String): String? {
            val target = relativeNoteTarget(rawTarget, fromSourcePath) ?: return null
            if (target.path.isEmpty()) return resolveLogical("/") ?: ROOT_README
            val storageLink = !target.trailingSlash && target.path.endsWith(".md", ignoreCase = true)
            if (storageLink) storage[comparisonKey(target.path)]?.let { return it }
            resolveLogical(target.path)?.let { return it }
            return normalize(if (storageLink) target.path else "${target.path}.md")
        }

        fun existingLink(rawTarget: String, fromSourcePath: String): String? =
            resolveLink(rawTarget, fromSourcePath)?.let { storage[comparisonKey(it)] }

        fun existingDocumentReference(rawTarget: String, fromSourcePath: String): String? {
            val target = rawTarget.trim()
            if (target.startsWith("./") || target.startsWith("../")) {
                return existingLink(target, fromSourcePath)
            }
            return existingLink(target, ROOT_README) ?: existingLink(target, fromSourcePath)
        }

        fun linkedNote(rawTarget: String, fromSourcePath: String): String? =
            existingLink(rawTarget, fromSourcePath)
                ?: rawTarget.trim().takeIf { '/' !in it && !isExternalURL(it) }
                    ?.removeSuffix(".md")?.let { storageByStem[comparisonKey(it)] }

        private fun comparisonKey(value: String): String =
            Normalizer.normalize(value, Normalizer.Form.NFC).lowercase(Locale.ROOT)
    }

    fun resolveLink(rawTarget: String, fromSourcePath: String): String? {
        val target = relativeNoteTarget(rawTarget, fromSourcePath) ?: return null
        if (target.path.isEmpty()) return ROOT_README
        return normalize(when {
            target.trailingSlash -> "${target.path}/$ROOT_README"
            target.path.endsWith(".md", ignoreCase = true) -> target.path
            else -> "${target.path}.md"
        })
    }

    private data class RelativeNoteTarget(val path: String, val trailingSlash: Boolean)

    private fun relativeNoteTarget(rawTarget: String, fromSourcePath: String): RelativeNoteTarget? {
        var target = rawTarget.trim()
        if (target.isEmpty() || isExternalURL(target)) return null
        if (target.startsWith("<") && target.endsWith(">") && target.length >= 2) {
            target = target.substring(1, target.length - 1)
        }
        val hashIdx = target.indexOf('#')
        if (hashIdx >= 0) target = target.substring(0, hashIdx)
        val queryIdx = target.indexOf('?')
        if (queryIdx >= 0) target = target.substring(0, queryIdx)
        target = percentDecodePreservingPlus(target)
        if (target.isEmpty() || target.contains('\\') || target.contains('\u0000')) return null

        val isRootRelative = target.startsWith("/")
        val stack = if (isRootRelative) {
            mutableListOf()
        } else {
            parentDirectory(fromSourcePath).split('/').filter { it.isNotEmpty() }.toMutableList()
        }

        val trailingSlash = target.endsWith("/")
        val parts = target.split('/').filter { it.isNotEmpty() }
        for (part in parts) {
            when (part) {
                "." -> continue
                ".." -> {
                    if (stack.isEmpty()) return null
                    stack.removeAt(stack.lastIndex)
                }
                else -> {
                    if (part.startsWith(".") || part.contains(':')) return null
                    stack.add(part)
                }
            }
        }

        return RelativeNoteTarget(stack.joinToString("/"), trailingSlash)
    }

    fun relativeLink(from: String, to: String): String {
        val baseParts = parentDirectory(from).split('/').filter { it.isNotEmpty() }
        val targetParts = to.split('/').filter { it.isNotEmpty() }
        var common = 0
        while (common < baseParts.size &&
            common < targetParts.size - 1 &&
            baseParts[common] == targetParts[common]
        ) {
            common++
        }
        val ups = List(baseParts.size - common) { ".." }
        val downs = if (common < targetParts.size) targetParts.subList(common, targetParts.size) else emptyList()
        return (ups + downs).joinToString("/")
    }

    fun slugify(input: String): String {
        val decomposed = Normalizer.normalize(input, Normalizer.Form.NFD)
        val folded = diacriticMarkRegex.replace(decomposed, "").lowercase()
        val sb = StringBuilder()
        var previousDash = false
        var i = 0
        while (i < folded.length) {
            val cp = folded.codePointAt(i)
            val charCount = Character.charCount(cp)
            if (Character.isLetterOrDigit(cp)) {
                sb.appendCodePoint(cp)
                previousDash = false
            } else if (!previousDash && sb.isNotEmpty()) {
                sb.append('-')
                previousDash = true
            }
            i += charCount
        }
        while (sb.endsWith("-")) {
            sb.deleteCharAt(sb.length - 1)
        }
        val trimmed = if (sb.codePointCount(0, sb.length) > 64) {
            sb.substring(0, sb.offsetByCodePoints(0, 64))
        } else {
            sb.toString()
        }
        return trimmed.ifEmpty { "note" }
    }

    fun proposeChildPath(label: String, fromParentPath: String, existingPaths: Set<String>): String {
        val slug = slugify(label)
        val dir = Catalog(existingPaths).companionDirectory(fromParentPath)
        val lowerExisting = existingPaths.map { it.lowercase() }.toSet()

        fun candidate(name: String): String =
            if (dir.isEmpty()) "$name.md" else "$dir/$name.md"

        var path = candidate(slug)
        var suffix = 2
        while (path.lowercase() in lowerExisting) {
            path = candidate("$slug-$suffix")
            suffix++
        }
        return path
    }

    fun displayName(forPath: String): String {
        if (forPath.equals(ROOT_README, ignoreCase = true)) {
            return "Notes"
        }
        val parts = forPath.split('/').filter { it.isNotEmpty() }
        val stem: String = if (isReadme(forPath) && parts.size >= 2) {
            parts[parts.size - 2]
        } else {
            val last = parts.lastOrNull() ?: forPath
            if (last.lowercase().endsWith(".md")) last.dropLast(3) else last
        }
        val match = leadingIsoDatePattern.matchEntire(stem)
        if (match != null) {
            val datePart = match.groupValues[1]
            val restRaw = match.groupValues[2]
            if (restRaw.isEmpty()) return datePart
            val rest = restRaw.replace('-', ' ').replace('_', ' ').trim()
            return if (rest.isEmpty()) datePart else "$datePart $rest"
        }
        val spaced = stem.replace('-', ' ').replace('_', ' ')
        if (spaced.isEmpty()) return "Untitled"
        return spaced.first().uppercaseChar() + spaced.drop(1)
    }

    fun fileStem(forPath: String): String {
        val parts = forPath.split('/').filter { it.isNotEmpty() }
        if (isReadme(forPath)) {
            return if (parts.size >= 2) parts[parts.size - 2] else "README"
        }
        val last = parts.lastOrNull() ?: forPath
        return if (last.lowercase().endsWith(".md")) last.dropLast(3) else last
    }

    fun fileName(forPath: String): String {
        val trimmed = forPath.trim('/')
        if (trimmed.isEmpty()) return ROOT_README
        return trimmed.split('/').lastOrNull { it.isNotEmpty() } ?: trimmed
    }

    fun parentDirectoryName(forPath: String): String? {
        val parts = forPath.split('/').filter { it.isNotEmpty() }
        if (isReadme(forPath)) {
            return if (parts.size >= 3) parts[parts.size - 3] else null
        }
        return if (parts.size >= 2) parts[parts.size - 2] else null
    }

    fun firstPathSegment(forPath: String): String? {
        val parts = forPath.split('/').filter { it.isNotEmpty() }
        if (isReadme(forPath)) {
            return if (parts.size >= 3) parts.first() else null
        }
        return if (parts.size >= 2) parts.first() else null
    }

    fun navigationTrail(toTargetPath: String, existingPaths: Set<String>): List<String> {
        val normalized = normalize(toTargetPath) ?: return emptyList()
        if (normalized.equals(ROOT_README, ignoreCase = true)) {
            return emptyList()
        }
        val canonicalByLower = mutableMapOf<String, String>()
        for (existing in existingPaths) {
            canonicalByLower[existing.lowercase()] = existing
        }
        val canonicalTarget = canonicalByLower[normalized.lowercase()] ?: normalized
        val parts = canonicalTarget.split('/').filter { it.isNotEmpty() }
        val dropCount = if (isReadme(canonicalTarget)) 2 else 1
        val ancestorSegments = if (parts.size > dropCount) parts.dropLast(dropCount) else emptyList()

        val trail = mutableListOf<String>()
        var prefix = ""
        for (segment in ancestorSegments) {
            prefix = if (prefix.isEmpty()) segment else "$prefix/$segment"
            val leaf = canonicalByLower["${prefix.lowercase()}.md"]
            if (leaf != null && !leaf.equals(canonicalTarget, ignoreCase = true)) {
                trail.add(leaf)
            } else {
                val readme = canonicalByLower["${prefix.lowercase()}/readme.md"]
                if (readme != null && !readme.equals(canonicalTarget, ignoreCase = true)) {
                    trail.add(readme)
                }
            }
        }
        trail.add(canonicalTarget)
        return trail
    }

    private fun percentDecodePreservingPlus(raw: String): String {
        if (!raw.contains('%')) return raw
        val preserved = raw.replace("+", "%2B")
        return try {
            URLDecoder.decode(preserved, StandardCharsets.UTF_8.name())
        } catch (_: IllegalArgumentException) {
            raw
        }
    }
}
