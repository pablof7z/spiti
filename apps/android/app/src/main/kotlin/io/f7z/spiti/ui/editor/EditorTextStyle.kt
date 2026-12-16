package io.f7z.spiti.ui.editor

import androidx.compose.material3.ColorScheme
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.TextRange
import io.f7z.spiti.domain.markdown.MarkdownEditingProjection
import io.f7z.spiti.domain.markdown.MarkdownEmphasis
import io.f7z.spiti.domain.markdown.Utf16Range
import io.f7z.spiti.domain.markdown.WorkspaceHashtags

private val codeTokens = Regex(
    """(//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b\d+(?:\.\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b)""",
)
private val keywords = setOf(
    "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
    "def", "do", "else", "enum", "export", "extension", "false", "for", "from",
    "fun", "func", "guard", "if", "import", "in", "interface", "let", "match", "new",
    "nil", "none", "null", "package", "private", "protocol", "public", "return",
    "struct", "switch", "throw", "true", "try", "type", "val", "var", "when",
    "while", "with", "yield",
)

internal fun highlightCode(source: String, scheme: ColorScheme): AnnotatedString = buildAnnotatedString {
    append(source)
    styleCode(source, 0, scheme)
}

private fun AnnotatedString.Builder.styleCode(source: String, start: Int, scheme: ColorScheme) {
    for (match in codeTokens.findAll(source)) {
        val token = match.value
        val style = when {
            token.startsWith("//") || token.startsWith("/*") ->
                SpanStyle(color = scheme.onSurfaceVariant, fontStyle = FontStyle.Italic)
            token.startsWith('"') || token.startsWith('\'') -> SpanStyle(color = scheme.tertiary)
            token.first().isDigit() -> SpanStyle(color = scheme.secondary)
            token.lowercase() in keywords -> SpanStyle(color = scheme.tertiary, fontWeight = FontWeight.Medium)
            else -> continue
        }
        addStyle(style, start + match.range.first, start + match.range.last + 1)
    }
}

internal class EditorTextStyle(
    private val source: String,
    selection: TextRange,
    private val scheme: ColorScheme,
) : VisualTransformation {
    private val projection = MarkdownEditingProjection.build(source, Utf16Range(selection.min, selection.max))

    fun displayOffset(offset: Int): Int = projection.sourceToDisplay(offset)

    override fun filter(text: AnnotatedString): TransformedText {
        if (text.text != source) return TransformedText(text, OffsetMapping.Identity)
        val styled = buildAnnotatedString {
            append(projection.text)
            fun span(style: SpanStyle, start: Int, end: Int) {
                addStyle(style, displayOffset(start), displayOffset(end))
            }
            for (range in projection.codeRanges) {
                val start = displayOffset(range.start)
                val end = displayOffset(range.endExclusive)
                addStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = scheme.surfaceContainer), start, end)
                styleCode(projection.text.substring(start, end), start, scheme)
            }
            for (inline in projection.inlineSpans) {
                val style = when (inline.style) {
                    MarkdownEmphasis.STRONG_EMPHASIS -> SpanStyle(fontWeight = FontWeight.Bold, fontStyle = FontStyle.Italic)
                    MarkdownEmphasis.STRONG -> SpanStyle(fontWeight = FontWeight.Bold)
                    MarkdownEmphasis.EMPHASIS -> SpanStyle(fontStyle = FontStyle.Italic)
                    MarkdownEmphasis.STRIKE -> SpanStyle(textDecoration = TextDecoration.LineThrough)
                    MarkdownEmphasis.CODE -> SpanStyle(fontFamily = FontFamily.Monospace, background = scheme.surfaceContainer)
                }
                span(style, inline.content.start, inline.content.endExclusive)
            }
            for (tag in WorkspaceHashtags.spans(text.text)) {
                if (projection.codeRanges.none { it.intersects(tag.range) }) {
                    span(SpanStyle(fontWeight = FontWeight.Medium), tag.range.start, tag.range.endExclusive)
                }
            }
            for (original in text.spanStyles) span(original.item, original.start, original.end)
        }
        val mapping = object : OffsetMapping {
            override fun originalToTransformed(offset: Int): Int = projection.sourceToDisplay(offset)

            override fun transformedToOriginal(offset: Int): Int = projection.displayToSource(offset)
        }
        return TransformedText(styled, mapping)
    }
}
