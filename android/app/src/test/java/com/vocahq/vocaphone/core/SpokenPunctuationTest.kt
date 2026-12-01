package com.vocahq.vocaphone.core

import com.vocahq.vocaphone.settings.VocaPhoneSettings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** `assets/dictation/spoken_punctuation.json`, which `SpokenPunctuationTests.swift` reads too. */
class SpokenPunctuationTest {

    @Test
    fun stage() {
        val cases = FinishingFixtures.cases("spoken_punctuation.json", "apply")
        assertTrue(cases.size > 40)
        for (case in cases) {
            val text = case.getString("text")
            assertEquals(text, case.getString("expected"), SpokenPunctuation.apply(text))
        }
    }

    @Test
    fun funnel() {
        val cases = FinishingFixtures.cases("spoken_punctuation.json", "funnel")
        assertTrue(cases.isNotEmpty())
        for (case in cases) {
            val text = case.getString("text")
            val style = style(case.getString("style"))
            val finished = DictatedTranscript.finished(
                text,
                style = style,
                language = case.optString("language", "en"),
                repairSpeech = true,
                spokenPunctuation = true,
            )
            assertEquals("$text · $style", case.getString("expected"), finished)
        }
    }

    /** A dictated break at either end reaches the field; ordinary trimming is unchanged without the setting. */
    @Test
    fun insertion() {
        val cases = FinishingFixtures.cases("spoken_punctuation.json", "insertion")
        assertTrue(cases.isNotEmpty())
        for (case in cases) {
            val text = case.getString("text")
            val finished = DictatedTranscript.finished(
                text,
                style = WritingStyle.FORMAL,
                language = "en",
                repairSpeech = true,
                spokenPunctuation = true,
            )
            val inserted = TextInsertion.preparedTranscript(
                finished,
                case.getString("before"),
                case.getString("after"),
                keepsEdgeBreaks = true,
            )
            assertEquals(text, case.getString("expected"), inserted)
            // The floating mic's path: the whole field, spliced at the cursor.
            val before = case.getString("before")
            val after = case.getString("after")
            val plan = TextInsertion.plan(before + after, before.length, before.length, finished, keepsEdgeBreaks = true)
            assertEquals("$text · floating", before + case.getString("expected") + after, plan?.updatedText)
        }
        assertEquals(null, TextInsertion.plan("Dear Sam,", 9, 9, "\n\n"))
        // The floating mic's path in a one-line field: no plan, so the field
        // and its selection are never set to anything.
        assertEquals(
            null,
            TextInsertion.plan("Dear Sam,", 0, 4, "\n\n", InsertionFit.Field.SINGLE_LINE, keepsEdgeBreaks = true),
        )
        assertEquals("Hello.", TextInsertion.preparedTranscript("Hello.\n", "", ""))
    }

    /**
     * The insertion fit and a dictated break together: after a break the text
     * starts a new line and before one it ends its line, so neither side is
     * fitted to the sentence around the cursor; a one-line field trims them.
     */
    @Test
    fun `insertion with fit`() {
        val cases = FinishingFixtures.cases("spoken_punctuation.json", "insertionFit")
        assertTrue(cases.isNotEmpty())
        val style = InsertionFit.Style(capitalizes = true, english = true)
        for (case in cases) {
            val text = case.getString("text")
            val finished = DictatedTranscript.finished(
                text,
                style = WritingStyle.FORMAL,
                language = "en",
                repairSpeech = true,
                spokenPunctuation = true,
            )
            val field = InsertionFit.Field.entries.first { it.wireValue == case.getString("field") }
            val inserted = TextInsertion.preparedTranscript(
                finished,
                case.getString("before"),
                case.getString("after"),
                field,
                style,
                keepsEdgeBreaks = true,
            )
            assertEquals("$text · $field", case.getString("expected"), inserted)
        }
    }

    /** Off, the names stay words: the setting is what turns them into marks. */
    @Test
    fun `off by default`() {
        assertFalse(VocaPhoneSettings().spokenPunctuation)
        assertEquals(
            "Hi dana comma thanks.",
            DictatedTranscript.finished("hi dana comma thanks", style = WritingStyle.FORMAL, language = "en", repairSpeech = true),
        )
    }

    private fun style(name: String): WritingStyle = when (name) {
        "veryCasual" -> WritingStyle.VERY_CASUAL
        else -> WritingStyle.valueOf(name.uppercase())
    }
}
