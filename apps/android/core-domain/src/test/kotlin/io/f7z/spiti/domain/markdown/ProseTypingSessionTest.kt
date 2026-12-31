package io.f7z.spiti.domain.markdown

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProseTypingSessionTest {
    @Test
    fun insertsAndOvertypesNestedClosersWithoutOvertypingAuthoredText() {
        val session = ProseTypingSession()
        val open = requireNotNull(session.edit("", caret(0), "(", caret(1)))
        assertEquals("()", open.applyTo(""))
        assertEquals(caret(1), open.selection)

        val nested = requireNotNull(session.edit("()", caret(1), "([)", caret(2)))
        assertEquals("([])", nested.applyTo("()"))
        assertNull(session.edit("([])", caret(2), "([x])", caret(3)))

        val inner = requireNotNull(session.edit("([x])", caret(3), "([x]])", caret(4)))
        val outer = requireNotNull(session.edit("([x])", inner.selection, "([x]))", caret(5)))
        assertEquals("([x])", outer.applyTo("([x])"))
        assertEquals(caret(5), outer.selection)
        assertNull(session.edit("()", caret(1), "())", caret(2)))
    }

    @Test
    fun keepsTheTrackedCloserWhenTheImeCommitsAWord() {
        val session = ProseTypingSession()
        val open = requireNotNull(session.edit("", caret(0), "(", caret(1)))
        assertNull(session.edit("()", open.selection, "(tent)", caret(5)))
        val close = requireNotNull(session.edit("(tent)", caret(5), "(tent))", caret(6)))
        assertEquals("(tent)", close.applyTo("(tent)"))
        assertEquals(caret(6), close.selection)
    }

    @Test
    fun keepsTheTrackedCloserAcrossCompositionAndSelectionUpdates() {
        val session = ProseTypingSession()
        val open = requireNotNull(session.edit("", caret(0), "(", caret(1)))
        assertNull(session.edit("()", open.selection, "(ten)", caret(4), allowFormatting = false))
        assertNull(session.edit("(ten)", caret(4), "(tent)", caret(5), allowFormatting = false))
        assertNull(session.edit("(tent)", caret(5), "(tent)", caret(1)))
        assertNull(session.edit("(tent)", caret(1), "(tent)", caret(5)))
        val close = requireNotNull(session.edit("(tent)", caret(5), "(tent))", caret(6)))
        assertEquals("(tent)", close.applyTo("(tent)"))
    }

    @Test
    fun wrapsUtf16SelectionAndDeletesEmptyPairs() {
        val session = ProseTypingSession()
        val wrap = requireNotNull(session.edit("a🧺b", Utf16Range(1, 3), "a[b", caret(2)))
        assertEquals("a[🧺]b", wrap.applyTo("a🧺b"))
        assertEquals(Utf16Range(2, 4), wrap.selection)

        val delete = requireNotNull(session.edit("a[]b", caret(2), "a]b", caret(1)))
        assertEquals("ab", delete.applyTo("a[]b"))
        assertEquals(caret(1), delete.selection)
    }

    @Test
    fun preservesMarkdownLinkAndApostropheTypingAndCompletesTripleFence() {
        val session = ProseTypingSession()
        assertNull(session.edit("[label]", caret(7), "[label](", caret(8)))
        assertNull(session.edit("don", caret(3), "don'", caret(4)))
        val first = requireNotNull(session.edit("", caret(0), "`", caret(1)))
        assertEquals("``", first.applyTo(""))
        val second = requireNotNull(session.edit("``", first.selection, "```", caret(2)))
        assertEquals("``", second.applyTo("``"))
        val third = requireNotNull(session.edit("``", second.selection, "```", caret(3)))
        assertEquals("```\n```", third.applyTo("``"))
    }

    private fun caret(offset: Int) = Utf16Range.ofLength(offset, 0)
}
