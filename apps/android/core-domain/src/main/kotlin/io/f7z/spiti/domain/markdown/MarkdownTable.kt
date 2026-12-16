package io.f7z.spiti.domain.markdown

enum class MarkdownTableAlignment { START, CENTER, END }

class MarkdownTable private constructor(
    private val source: String,
    private val lines: List<String>,
    private val cellsByLine: List<List<Utf16Range>>,
    private val eol: String,
) {
    val columnCount: Int get() = cellsByLine.first().size
    val rowCount: Int get() = lines.size - 2

    private fun lineIndex(row: Int): Int = if (row < 0) 0 else row + 2

    fun cell(row: Int, column: Int): String =
        cellsByLine[lineIndex(row)].getOrNull(column)?.substring(lines[lineIndex(row)])
            ?.replace("\\|", "|").orEmpty()

    fun alignment(column: Int): MarkdownTableAlignment {
        val token = cellsByLine[1].getOrNull(column)?.substring(lines[1]).orEmpty()
        return when {
            token.startsWith(':') && token.endsWith(':') -> MarkdownTableAlignment.CENTER
            token.endsWith(':') -> MarkdownTableAlignment.END
            else -> MarkdownTableAlignment.START
        }
    }

    fun replacingCell(row: Int, column: Int, value: String): String {
        if (cell(row, column) == value) return source
        val index = lineIndex(row)
        val range = cellsByLine[index].getOrNull(column)
        val replacement = encodeCell(value)
        val nextRow = if (range == null) {
            renderRow(rowCells(index).toMutableList().apply {
                while (size <= column) add("")
                this[column] = replacement
            })
        } else {
            lines[index].replaceRange(range.start, range.endExclusive, replacement)
        }
        return lines.toMutableList().apply { set(index, nextRow) }.joinToString(eol)
    }

    fun insertingRow(after: Int): String =
        lines.toMutableList().apply {
            add((after + 3).coerceIn(2, size), renderRow(List(columnCount) { "" }))
        }.joinToString(eol)

    fun insertingColumn(after: Int): String = lines.indices.joinToString(eol) { index ->
        renderRow(rowCells(index).toMutableList().apply {
            while (size < columnCount) add("")
            add((after + 1).coerceIn(0, size), if (index == 1) "---" else "")
        })
    }

    private fun rowCells(index: Int): List<String> =
        cellsByLine[index].map { it.substring(lines[index]) }

    companion object {
        private val delimiter = Regex("""^:?-{3,}:?$""")

        fun startsAt(header: String, divider: String): Boolean {
            if ('|' !in header) return false
            val headerCells = cellRanges(header)
            val rules = cellRanges(divider)
            return rules.isNotEmpty() && headerCells.size == rules.size &&
                rules.all { delimiter.matches(it.substring(divider)) }
        }

        fun parse(source: String): MarkdownTable? {
            val lines = source.split('\n').map { it.removeSuffix("\r") }
            if (lines.size < 2 || !startsAt(lines[0], lines[1])) return null
            return MarkdownTable(source, lines, lines.map(::cellRanges), if ("\r\n" in source) "\r\n" else "\n")
        }

        private fun cellRanges(line: String): List<Utf16Range> {
            val start = line.indexOfFirst { !it.isWhitespace() }
            if (start < 0) return emptyList()
            val end = line.indexOfLast { !it.isWhitespace() } + 1
            val ranges = mutableListOf<Utf16Range>()
            fun appendCell(from: Int, to: Int) {
                val textStart = (from until to).firstOrNull { !line[it].isWhitespace() }
                    ?: ((from + to) / 2)
                val textEnd = (textStart until to).lastOrNull { !line[it].isWhitespace() }
                    ?.plus(1) ?: textStart
                ranges.add(Utf16Range(textStart, textEnd))
            }
            var cellStart = if (line[start] == '|') start + 1 else start
            var escapes = 0
            for (index in cellStart until end) {
                val char = line[index]
                if (char == '|' && escapes % 2 == 0) {
                    appendCell(cellStart, index)
                    cellStart = index + 1
                }
                escapes = if (char == '\\') escapes + 1 else 0
            }
            if (cellStart < end || ranges.isEmpty()) appendCell(cellStart, end)
            return ranges
        }

        private fun encodeCell(value: String): String = buildString {
            for (character in value) {
                when (character) {
                    '|' -> append("\\|")
                    '\r', '\n' -> append(' ')
                    else -> append(character)
                }
            }
        }

        private fun renderRow(cells: List<String>): String =
            cells.joinToString(separator = " | ", prefix = "| ", postfix = " |")
    }
}
