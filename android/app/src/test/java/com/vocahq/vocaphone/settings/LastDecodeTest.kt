package com.vocahq.vocaphone.settings

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

class LastDecodeTest {

    @Test
    fun `one stored value is decoded once however many read it`() {
        var decodes = 0
        val decoded = LastDecode<List<Int>, String> { decodes++; it.toString() }
        val stored = listOf(1)

        assertSame(decoded.of(stored), decoded.of(stored))
        assertEquals(1, decodes)
    }

    @Test
    fun `a written value is never answered from the one before it`() {
        val decoded = LastDecode<List<Int>, String> { it.toString() }

        assertEquals("[1]", decoded.of(listOf(1)))
        assertEquals("[2]", decoded.of(listOf(2)))
        assertEquals("[1]", decoded.of(listOf(1)))
    }

    @Test
    fun `a clip expires between two reads of the same decode`() {
        val hour = ClipboardRetention.ONE_HOUR.millis
        val settings = VocaPhoneSettings(
            clipboardEntries = listOf(
                ClipEntry("pinned", copiedAtMillis = 0, pinned = true),
                ClipEntry("new", copiedAtMillis = 1_000),
                ClipEntry("old", copiedAtMillis = 0),
            ),
            clipboardHistory = listOf("pinned", "new", "old"),
            clipboardRetention = ClipboardRetention.ONE_HOUR,
        )

        assertSame(settings, settings.withoutExpiredClips(hour - 1))
        val later = settings.withoutExpiredClips(hour)
        assertEquals(listOf("pinned", "new"), later.clipboardEntries.map { it.text })
        assertEquals(listOf("pinned", "new"), later.clipboardHistory)
    }
}
