package com.vocahq.vocaphone.ime

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The Compose compiler keeps the first reference made to a local function, with
 * everything that function captured at the time. Handed to
 * `rememberUpdatedState`, it leaves the keys working with the settings of the
 * first field the keyboard opened in: no autocorrect after a search box.
 */
class KeyHandlersTest {
    @Test
    fun `no key handler is kept as a function reference`() {
        val source = File("src/main/java/com/vocahq/vocaphone/ime/VocaPhoneKeyboard.kt").readText()
        val kept = Regex("""rememberUpdatedState(<[^\n]*>)?\(\s*::\w+""").findAll(source).map { it.value }.toList()
        assertEquals(emptyList<String>(), kept)
    }
}
