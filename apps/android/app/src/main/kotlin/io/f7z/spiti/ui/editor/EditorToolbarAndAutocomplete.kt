package io.f7z.spiti.ui.editor

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.FormatIndentDecrease
import androidx.compose.material.icons.automirrored.filled.FormatIndentIncrease
import androidx.compose.material.icons.automirrored.filled.FormatListBulleted
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.FormatBold
import androidx.compose.material.icons.filled.FormatItalic
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Tag
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.markdown.AutocompleteTrigger
import io.f7z.spiti.domain.markdown.MarkdownEdit
import io.f7z.spiti.domain.markdown.NoteMarkdown
import io.f7z.spiti.domain.markdown.SmartURLPaste
import io.f7z.spiti.domain.markdown.TextSplice
import io.f7z.spiti.domain.markdown.Utf16Range
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.TimeUnit

object MarkdownFormattingActions {
    fun toggleHeading(value: TextFieldValue, level: Int): TextFieldValue {
        val clamped = level.coerceIn(1, 3)
        val text = value.text
        val caret = value.selection.min.coerceIn(0, text.length)
        val lineStart = lineStartAt(text, caret)
        val lineEnd = lineEndAt(text, caret)
        val line = text.substring(lineStart, lineEnd)
        val existingHashes = line.takeWhile { it == '#' }.length
        val hasHeadingSpace = existingHashes in 1..6 &&
            line.length > existingHashes &&
            line[existingHashes] == ' '

        val targetPrefix = "#".repeat(clamped) + " "
        val replacementLine: String
        val delta: Int
        if (hasHeadingSpace && existingHashes == clamped) {
            replacementLine = line.substring(existingHashes + 1)
            delta = -(existingHashes + 1)
        } else if (hasHeadingSpace) {
            replacementLine = targetPrefix + line.substring(existingHashes + 1)
            delta = targetPrefix.length - (existingHashes + 1)
        } else {
            replacementLine = targetPrefix + line
            delta = targetPrefix.length
        }

        val updated = text.substring(0, lineStart) + replacementLine + text.substring(lineEnd)
        val nextCaret = (caret + delta).coerceIn(lineStart, lineStart + replacementLine.length)
        return TextFieldValue(text = updated, selection = TextRange(nextCaret))
    }

    fun wrapInlineStyle(value: TextFieldValue, marker: String): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val selected = text.substring(start, end)
        val mLen = marker.length

        if (selected.length >= mLen * 2 &&
            selected.startsWith(marker) &&
            selected.endsWith(marker)
        ) {
            val inner = selected.substring(mLen, selected.length - mLen)
            val updated = text.substring(0, start) + inner + text.substring(end)
            return TextFieldValue(
                text = updated,
                selection = TextRange(start, start + inner.length),
            )
        }

        if (start >= mLen &&
            end + mLen <= text.length &&
            text.substring(start - mLen, start) == marker &&
            text.substring(end, end + mLen) == marker
        ) {
            val updated = text.substring(0, start - mLen) + selected + text.substring(end + mLen)
            return TextFieldValue(
                text = updated,
                selection = TextRange(start - mLen, end - mLen),
            )
        }

        val wrapped = "$marker$selected$marker"
        val updated = text.substring(0, start) + wrapped + text.substring(end)
        val nextSelection = if (start == end) {
            TextRange(start + mLen)
        } else {
            TextRange(start + mLen, end + mLen)
        }
        return TextFieldValue(text = updated, selection = nextSelection)
    }

    fun toggleLinePrefix(value: TextFieldValue, prefix: String): TextFieldValue {
        val text = value.text
        val caret = value.selection.min.coerceIn(0, text.length)
        val lineStart = lineStartAt(text, caret)
        val lineEnd = lineEndAt(text, caret)
        val line = text.substring(lineStart, lineEnd)
        val leadingWs = line.takeWhile { it == ' ' || it == '\t' }
        val rest = line.substring(leadingWs.length)

        val candidates = listOf("- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ ")
        val matchedPrefix = candidates.firstOrNull { rest.startsWith(it) }
        val newRest: String
        val delta: Int
        if (matchedPrefix == prefix ||
            (prefix == "- [ ] " && (matchedPrefix == "- [x] " || matchedPrefix == "- [X] "))
        ) {
            newRest = rest.substring(matchedPrefix.length)
            delta = -matchedPrefix.length
        } else if (matchedPrefix != null) {
            newRest = prefix + rest.substring(matchedPrefix.length)
            delta = prefix.length - matchedPrefix.length
        } else {
            newRest = prefix + rest
            delta = prefix.length
        }

        val newLine = leadingWs + newRest
        val updated = text.substring(0, lineStart) + newLine + text.substring(lineEnd)
        val nextCaret = (caret + delta).coerceIn(lineStart, lineStart + newLine.length)
        return TextFieldValue(text = updated, selection = TextRange(nextCaret))
    }

    fun insertCode(value: TextFieldValue): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val selected = text.substring(start, end)
        if (selected.contains('\n')) {
            val block = "```\n$selected\n```"
            val updated = text.substring(0, start) + block + text.substring(end)
            return TextFieldValue(
                text = updated,
                selection = TextRange(start + 4, start + 4 + selected.length),
            )
        }
        return wrapInlineStyle(value, "`")
    }

    fun insertLink(value: TextFieldValue): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val selected = text.substring(start, end)
        val snippet = if (selected.isNotEmpty()) {
            "[$selected](https://)"
        } else {
            "[](https://)"
        }
        val updated = text.substring(0, start) + snippet + text.substring(end)
        val caret = if (selected.isNotEmpty()) {
            start + selected.length + 3 + "https://".length
        } else {
            start + 1
        }
        return TextFieldValue(text = updated, selection = TextRange(caret))
    }

    fun adjustIndent(value: TextFieldValue, outdent: Boolean): TextFieldValue {
        val text = value.text
        val caret = value.selection.min.coerceIn(0, text.length)
        val lineStart = lineStartAt(text, caret)
        val lineEnd = lineEndAt(text, caret)
        val line = text.substring(lineStart, lineEnd)
        val updatedLine: String
        val delta: Int
        if (outdent) {
            val drop = when {
                line.startsWith("\t") -> 1
                line.startsWith("  ") -> 2
                line.startsWith(" ") -> 1
                else -> 0
            }
            if (drop == 0) return value
            updatedLine = line.substring(drop)
            delta = -drop
        } else {
            updatedLine = "  $line"
            delta = 2
        }
        val updated = text.substring(0, lineStart) + updatedLine + text.substring(lineEnd)
        val nextCaret = (caret + delta).coerceIn(lineStart, lineStart + updatedLine.length)
        return TextFieldValue(text = updated, selection = TextRange(nextCaret))
    }

    fun insertSnippet(value: TextFieldValue, snippet: String): TextFieldValue {
        val start = value.selection.min.coerceIn(0, value.text.length)
        val end = value.selection.max.coerceIn(start, value.text.length)
        val updated = value.text.substring(0, start) + snippet + value.text.substring(end)
        val cursor = start + snippet.length
        return TextFieldValue(text = updated, selection = TextRange(cursor))
    }

    fun applyMarkdownEdit(value: TextFieldValue, edit: MarkdownEdit): TextFieldValue {
        if (edit.range.start < 0 || edit.range.endExclusive > value.text.length) return value
        val nextText = edit.applyTo(value.text)
        val sStart = edit.selection.start.coerceIn(0, nextText.length)
        val sEnd = edit.selection.endExclusive.coerceIn(sStart, nextText.length)
        return TextFieldValue(text = nextText, selection = TextRange(sStart, sEnd))
    }

    private fun lineStartAt(text: String, offset: Int): Int {
        if (offset <= 0) return 0
        val prevNl = text.lastIndexOf('\n', offset - 1)
        return if (prevNl < 0) 0 else prevNl + 1
    }

    private fun lineEndAt(text: String, offset: Int): Int {
        val nextNl = text.indexOf('\n', offset)
        return if (nextNl < 0) text.length else nextNl
    }
}

sealed class EditorAutocompleteItem(
    val id: String,
    val title: String,
    val subtitle: String?,
) {
    class Member(
        id: String,
        val displayName: String,
        val mentionReference: String,
    ) : EditorAutocompleteItem(id = "member:$id", title = displayName, subtitle = "Member")

    class Page(
        val path: String,
        title: String,
        val icon: String?,
        val relativeLink: String,
        val wikilinkTarget: String,
        directoryLabel: String?,
    ) : EditorAutocompleteItem(id = "page:$path", title = title, subtitle = directoryLabel)

    class Tag(
        val tag: String,
    ) : EditorAutocompleteItem(id = "tag:$tag", title = "#$tag", subtitle = null)

    fun replacementText(trigger: AutocompleteTrigger): String = when (this) {
        is Member -> "$mentionReference "
        is Page -> when (trigger) {
            is AutocompleteTrigger.Wikilink -> "[[$wikilinkTarget]] "
            is AutocompleteTrigger.Mention -> "[$title]($relativeLink) "
            is AutocompleteTrigger.Hashtag -> "[$title]($relativeLink) "
        }
        is Tag -> "#$tag "
    }
}

object EditorAutocompleteProvider {
    fun buildItems(
        trigger: AutocompleteTrigger,
        roster: HouseholdRoster?,
        index: WorkspaceIndex,
        currentNotePath: String,
    ): List<EditorAutocompleteItem> {
        val lowered = trigger.query.trim().lowercase(Locale.ROOT)
        return when (trigger) {
            is AutocompleteTrigger.Hashtag -> {
                index.allTags
                    .filter { lowered.isEmpty() || it.tag.lowercase(Locale.ROOT).contains(lowered) }
                    .take(10)
                    .map { EditorAutocompleteItem.Tag(it.tag) }
            }
            is AutocompleteTrigger.Wikilink -> {
                matchingPages(
                    index = index,
                    currentNotePath = currentNotePath,
                    loweredQuery = lowered,
                    limit = 12,
                )
            }
            is AutocompleteTrigger.Mention -> {
                val results = mutableListOf<EditorAutocompleteItem>()
                if (roster != null) {
                    val lookup = roster.asRosterLookup()
                    for (member in roster.choices) {
                        if (lowered.isEmpty() || member.name.lowercase(Locale.ROOT).contains(lowered)) {
                            results.add(
                                EditorAutocompleteItem.Member(
                                    id = member.id,
                                    displayName = member.choiceLabel(roster),
                                    mentionReference = member.reference(lookup.let { roster }),
                                )
                            )
                        }
                    }
                }
                results.addAll(
                    matchingPages(
                        index = index,
                        currentNotePath = currentNotePath,
                        loweredQuery = lowered,
                        limit = 10,
                    )
                )
                results.take(12)
            }
        }
    }

    fun applySelection(
        currentValue: TextFieldValue,
        trigger: AutocompleteTrigger,
        item: EditorAutocompleteItem,
    ): TextFieldValue {
        val text = currentValue.text
        val start = trigger.range.start.coerceIn(0, text.length)
        val end = trigger.range.endExclusive.coerceIn(start, text.length)
        val replacement = item.replacementText(trigger)
        val nextText = text.substring(0, start) + replacement + text.substring(end)
        val caret = start + replacement.length
        return TextFieldValue(text = nextText, selection = TextRange(caret))
    }

    private fun matchingPages(
        index: WorkspaceIndex,
        currentNotePath: String,
        loweredQuery: String,
        limit: Int,
    ): List<EditorAutocompleteItem.Page> {
        return index.entries
            .asSequence()
            .filter { !it.path.equals(currentNotePath, ignoreCase = true) }
            .filter {
                loweredQuery.isEmpty() ||
                    it.title.lowercase(Locale.ROOT).contains(loweredQuery) ||
                    it.path.lowercase(Locale.ROOT).contains(loweredQuery)
            }
            .take(limit)
            .map { entry ->
                val rel = WorkspacePath.relativeLink(from = currentNotePath, to = entry.path)
                val wiki = WorkspacePath.wikilinkTarget(rel, entry.path)
                EditorAutocompleteItem.Page(
                    path = entry.path,
                    title = entry.title,
                    icon = entry.icon,
                    relativeLink = rel,
                    wikilinkTarget = wiki,
                    directoryLabel = entry.directoryLabel,
                )
            }
            .toList()
    }
}

object UrlTitleFetcher {
    private const val MAX_BYTES = 65_536
    private const val MAX_REDIRECTS = 5

    private val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .callTimeout(4, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    }

    suspend fun fetchTitle(rawUrl: String): String? = withContext(Dispatchers.IO) {
        var currentUrl = rawUrl.trim()
        if (!SmartURLPaste.isPublicFetchableUrl(currentUrl)) return@withContext null

        repeat(MAX_REDIRECTS) {
            val request = Request.Builder()
                .url(currentUrl)
                .get()
                .header("Accept", "text/html,application/xhtml+xml")
                .build()

            val outcome = runCatching {
                client.newCall(request).execute().use { response ->
                    if (response.code in 300..399) {
                        val location = response.header("Location") ?: return@use FetchStep.Abort
                        val resolved = response.request.url.resolve(location)?.toString()
                            ?: return@use FetchStep.Abort
                        if (!SmartURLPaste.isPublicFetchableUrl(resolved)) return@use FetchStep.Abort
                        return@use FetchStep.Redirect(resolved)
                    }
                    if (!response.isSuccessful) return@use FetchStep.Abort

                    val finalUrl = response.request.url.toString()
                    if (!SmartURLPaste.isPublicFetchableUrl(finalUrl)) return@use FetchStep.Abort

                    val contentType = response.header("Content-Type")?.lowercase(Locale.ROOT).orEmpty()
                    val isExplicitHtml = contentType.contains("text/html") ||
                        contentType.contains("application/xhtml+xml")
                    if (contentType.isNotEmpty() && !isExplicitHtml) {
                        val nonHtml = contentType.startsWith("image/") ||
                            contentType.startsWith("video/") ||
                            contentType.startsWith("audio/") ||
                            contentType.contains("application/pdf") ||
                            contentType.contains("application/json") ||
                            contentType.contains("application/octet-stream") ||
                            contentType.contains("application/zip")
                        if (nonHtml) return@use FetchStep.Abort
                    }

                    val body = response.body ?: return@use FetchStep.Abort
                    val bytes = body.source().use { source ->
                        source.request(MAX_BYTES.toLong())
                        val buffer = source.buffer
                        val count = minOf(buffer.size, MAX_BYTES.toLong()).toInt()
                        val arr = ByteArray(count)
                        buffer.read(arr, 0, count)
                        arr
                    }
                    if (bytes.isEmpty()) return@use FetchStep.Abort

                    val html = String(bytes, StandardCharsets.UTF_8)
                    if (!isExplicitHtml) {
                        val lowered = html.lowercase(Locale.ROOT)
                        if (!lowered.contains("<title") &&
                            !lowered.contains("og:title") &&
                            !lowered.contains("twitter:title")
                        ) {
                            return@use FetchStep.Abort
                        }
                    }
                    FetchStep.Done(SmartURLPaste.extractHtmlTitle(html))
                }
            }.getOrElse { FetchStep.Abort }

            when (outcome) {
                FetchStep.Abort -> return@withContext null
                is FetchStep.Redirect -> currentUrl = outcome.nextUrl
                is FetchStep.Done -> return@withContext outcome.title
            }
        }
        null
    }

    private sealed interface FetchStep {
        data object Abort : FetchStep
        data class Redirect(val nextUrl: String) : FetchStep
        data class Done(val title: String?) : FetchStep
    }
}

object SmartUrlPasteHelper {
    fun decidePaste(
        current: TextFieldValue,
        pastedText: String,
    ): SmartURLPaste.PasteDecision {
        val doc = NoteMarkdown(current.text)
        val sel = Utf16Range(
            current.selection.min.coerceIn(0, current.text.length),
            current.selection.max.coerceIn(0, current.text.length),
        )
        return SmartURLPaste.decidePaste(document = doc, selection = sel, pastedText = pastedText)
    }

    /**
     * Detects when an OS paste action replaced the selection or inserted a standalone HTTP(S) URL
     * in a single [onValueChange] splice so [SmartURLPaste] can wrap selected text or schedule title upgrade.
     */
    fun detectFromSplice(
        previous: TextFieldValue,
        next: TextFieldValue,
    ): SmartURLPaste.PasteDecision? {
        val splice = TextSplice.diff(previous.text, next.text) ?: return null
        if (splice.inserted < 8) return null
        val inserted = next.text.substring(splice.start, splice.start + splice.inserted)
        if (SmartURLPaste.normalizedHttpUrl(inserted) == null) return null

        val prevStart = previous.selection.min.coerceIn(0, previous.text.length)
        val prevEnd = previous.selection.max.coerceIn(prevStart, previous.text.length)
        val selectionMatchesSplice = prevStart == splice.start && (prevEnd - prevStart) == splice.removed
        if (!selectionMatchesSplice) return null

        return decidePaste(previous, inserted)
    }
}

@Composable
fun EditorFormattingToolbar(
    value: TextFieldValue,
    onApplyValue: (TextFieldValue) -> Unit,
    onInsertPhoto: () -> Unit,
    onDone: () -> Unit,
    modifier: Modifier = Modifier,
    onInsertView: (() -> Unit)? = null,
) {
    val activeFormats = remember(value.text, value.selection) {
        val doc = NoteMarkdown(value.text)
        val start = value.selection.min.coerceIn(0, value.text.length)
        val end = value.selection.max.coerceIn(start, value.text.length)
        doc.activeFormats(Utf16Range(start, end))
    }

    Surface(
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        tonalElevation = 2.dp,
        modifier = modifier
            .fillMaxWidth()
            .testTag("editor-formatting-toolbar"),
    ) {
        Column {
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ToolbarTextChip(
                        label = "H1",
                        active = activeFormats.headingLevel == 1,
                        onClick = { onApplyValue(MarkdownFormattingActions.toggleHeading(value, 1)) },
                        testTag = "toolbar-h1",
                    )
                    ToolbarTextChip(
                        label = "H2",
                        active = activeFormats.headingLevel == 2,
                        onClick = { onApplyValue(MarkdownFormattingActions.toggleHeading(value, 2)) },
                        testTag = "toolbar-h2",
                    )
                    ToolbarIconButton(
                        icon = Icons.Default.FormatBold,
                        contentDescription = "Bold",
                        active = activeFormats.isBold,
                        onClick = { onApplyValue(MarkdownFormattingActions.wrapInlineStyle(value, "**")) },
                        testTag = "toolbar-bold",
                    )
                    ToolbarIconButton(
                        icon = Icons.Default.FormatItalic,
                        contentDescription = "Italic",
                        active = false,
                        onClick = { onApplyValue(MarkdownFormattingActions.wrapInlineStyle(value, "*")) },
                        testTag = "toolbar-italic",
                    )
                    ToolbarIconButton(
                        icon = Icons.Default.CheckBox,
                        contentDescription = "Checklist",
                        active = activeFormats.isChecklist,
                        onClick = { onApplyValue(MarkdownFormattingActions.toggleLinePrefix(value, "- [ ] ")) },
                        testTag = "toolbar-checklist",
                    )
                    ToolbarIconButton(
                        icon = Icons.AutoMirrored.Filled.FormatListBulleted,
                        contentDescription = "Bullet list",
                        active = activeFormats.isBullet,
                        onClick = { onApplyValue(MarkdownFormattingActions.toggleLinePrefix(value, "- ")) },
                        testTag = "toolbar-bullet",
                    )
                    ToolbarIconButton(
                        icon = Icons.Default.Code,
                        contentDescription = "Code",
                        active = false,
                        onClick = { onApplyValue(MarkdownFormattingActions.insertCode(value)) },
                        testTag = "toolbar-code",
                    )
                    ToolbarIconButton(
                        icon = Icons.Default.Link,
                        contentDescription = "Link",
                        active = false,
                        onClick = { onApplyValue(MarkdownFormattingActions.insertLink(value)) },
                        testTag = "toolbar-link",
                    )
                    if (onInsertView != null) {
                        ToolbarTextChip(
                            label = "Insert View",
                            active = false,
                            onClick = onInsertView,
                            testTag = "toolbar-insert-view",
                        )
                    }
                    ToolbarIconButton(
                        icon = Icons.Default.AddPhotoAlternate,
                        contentDescription = "Insert photo",
                        active = false,
                        onClick = onInsertPhoto,
                        testTag = "toolbar-photo",
                    )
                    ToolbarIconButton(
                        icon = Icons.AutoMirrored.Filled.FormatIndentDecrease,
                        contentDescription = "Outdent",
                        active = false,
                        onClick = { onApplyValue(MarkdownFormattingActions.adjustIndent(value, outdent = true)) },
                        testTag = "toolbar-outdent",
                    )
                    ToolbarIconButton(
                        icon = Icons.AutoMirrored.Filled.FormatIndentIncrease,
                        contentDescription = "Indent",
                        active = false,
                        onClick = { onApplyValue(MarkdownFormattingActions.adjustIndent(value, outdent = false)) },
                        testTag = "toolbar-indent",
                    )
                }

                Spacer(Modifier.width(4.dp))
                TextButton(
                    onClick = onDone,
                    modifier = Modifier.testTag("toolbar-done"),
                ) {
                    Text("Done", fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun ToolbarTextChip(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
    testTag: String,
) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = if (active) {
            MaterialTheme.colorScheme.primaryContainer
        } else {
            MaterialTheme.colorScheme.surfaceContainerHigh
        },
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .testTag(testTag),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            color = if (active) {
                MaterialTheme.colorScheme.onPrimaryContainer
            } else {
                MaterialTheme.colorScheme.onSurface
            },
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
        )
    }
}

@Composable
private fun ToolbarIconButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    contentDescription: String,
    active: Boolean,
    onClick: () -> Unit,
    testTag: String,
) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = if (active) {
            MaterialTheme.colorScheme.primaryContainer
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        modifier = Modifier
            .size(36.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .testTag(testTag),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = if (active) {
                MaterialTheme.colorScheme.onPrimaryContainer
            } else {
                MaterialTheme.colorScheme.onSurface
            },
            modifier = Modifier.padding(7.dp),
        )
    }
}

@Composable
fun EditorAutocompletePopover(
    trigger: AutocompleteTrigger,
    items: List<EditorAutocompleteItem>,
    onSelect: (EditorAutocompleteItem) -> Unit,
    modifier: Modifier = Modifier,
) {
    if (items.isEmpty()) return

    Surface(
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        shadowElevation = 6.dp,
        modifier = modifier
            .fillMaxWidth()
            .heightIn(max = 220.dp)
            .testTag("editor-autocomplete-popover"),
    ) {
        LazyColumn(modifier = Modifier.fillMaxWidth()) {
            items(items = items, key = { it.id }) { item ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onSelect(item) }
                        .padding(horizontal = 14.dp, vertical = 10.dp)
                        .testTag("autocomplete-item-${item.id}"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    when (item) {
                        is EditorAutocompleteItem.Member -> Icon(
                            imageVector = Icons.Default.Person,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                        is EditorAutocompleteItem.Page -> if (item.icon != null) {
                            Text(text = item.icon)
                        } else {
                            Icon(
                                imageVector = Icons.Default.Description,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                        is EditorAutocompleteItem.Tag -> Icon(
                            imageVector = Icons.Default.Tag,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp),
                        )
                    }

                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = item.title,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (!item.subtitle.isNullOrBlank()) {
                            Text(
                                text = item.subtitle,
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }

                    if (trigger is AutocompleteTrigger.Wikilink && item is EditorAutocompleteItem.Page) {
                        Text(
                            text = "[[…]]",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            }
        }
    }
}
