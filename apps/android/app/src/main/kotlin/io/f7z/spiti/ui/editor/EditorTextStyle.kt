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
import io.f7z.spiti.domain.markdown.MarkdownBlockKind
import io.f7z.spiti.domain.markdown.MarkdownBlocks
import io.f7z.spiti.domain.markdown.WorkspaceHashtags

private val inlineFormats = Regex(
    """(\*\*\*[^*\r\n]+\*\*\*|\*\*[^*\r\n]+\*\*|__[^_\r\n]+__|\*[^*\r\n]+\*|_[^_\r\n]+_|~~[^~\r\n]+~~|`[^`\r\n]+`)""",
)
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

internal fun editorTextStyle(scheme: ColorScheme): VisualTransformation = VisualTransformation { original ->
    val source = original.text
    val codeRanges = if ("```" in source || "~~~" in source) {
        MarkdownBlocks.parse(source).filter { it.kind == MarkdownBlockKind.CodeBlock }.map { it.rawRange }
    } else {
        emptyList()
    }
    val styled = buildAnnotatedString {
        append(original)
        for (range in codeRanges) {
            addStyle(
                SpanStyle(fontFamily = FontFamily.Monospace, background = scheme.surfaceContainer),
                range.start,
                range.endExclusive,
            )
            styleCode(range.substring(source), range.start, scheme)
        }
        for (match in inlineFormats.findAll(source)) {
            if (codeRanges.any { it.contains(match.range.first) }) continue
            val token = match.value
            val style = when {
                token.startsWith("***") -> SpanStyle(fontWeight = FontWeight.Bold, fontStyle = FontStyle.Italic)
                token.startsWith("**") || token.startsWith("__") -> SpanStyle(fontWeight = FontWeight.Bold)
                token.startsWith("~~") -> SpanStyle(textDecoration = TextDecoration.LineThrough)
                token.startsWith('`') -> SpanStyle(fontFamily = FontFamily.Monospace, background = scheme.surfaceContainer)
                else -> SpanStyle(fontStyle = FontStyle.Italic)
            }
            addStyle(style, match.range.first, match.range.last + 1)
        }
        for (tag in WorkspaceHashtags.spans(source)) {
            if (codeRanges.none { it.intersects(tag.range) }) {
                addStyle(SpanStyle(fontWeight = FontWeight.Medium), tag.range.start, tag.range.endExclusive)
            }
        }
    }
    TransformedText(styled, OffsetMapping.Identity)
}
