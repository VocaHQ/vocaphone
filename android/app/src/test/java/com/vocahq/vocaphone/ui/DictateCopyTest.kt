package com.vocahq.vocaphone.ui

import com.vocahq.vocaphone.core.DictationPhase
import com.vocahq.vocaphone.core.DictationState
import com.vocahq.vocaphone.dictation.DictationSource
import com.vocahq.vocaphone.dictation.isForScratchpad
import com.vocahq.vocaphone.settings.VocaPhoneSettings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DictateCopyTest {

    @Test
    fun idleDoesNotRepeatTapToDictate() {
        assertFalse(showDictateStatus(DictationPhase.IDLE))
        assertTrue(showDictateStatus(DictationPhase.LISTENING))
        assertTrue(showDictateStatus(DictationPhase.TRANSCRIBING))
        assertFalse(showDictateStatus(DictationPhase.FAILED))
    }

    @Test
    fun modelChipNamesTheOnDeviceModelOrGateway() {
        assertEquals(
            DictateCopy.NO_MODEL,
            dictateModelChipLabel(VocaPhoneSettings(localTranscriptionEnabled = true)),
        )
        assertEquals(
            DictateCopy.GATEWAY,
            dictateModelChipLabel(VocaPhoneSettings(localTranscriptionEnabled = false)),
        )
        assertEquals(
            "Parakeet TDT-CTC 110M English",
            dictateModelChipLabel(
                VocaPhoneSettings(
                    localTranscriptionEnabled = true,
                    localModelId = "parakeet-tdt-ctc-110m-en",
                ),
            ),
        )
        assertEquals("Parakeet TDT-CTC 110M", compactModelChipLabel("Parakeet TDT-CTC 110M English"))
        assertEquals("Parakeet TDT 0.6B", compactModelChipLabel("Parakeet TDT 0.6B"))
    }

    @Test
    fun actionLabelsStayShort() {
        assertEquals("Dictate", DictateCopy.DICTATE)
        assertEquals("Clear", DictateCopy.CLEAR)
        assertFalse(DictateCopy.DICTATE.contains("Tap"))
        assertFalse(DictateCopy.DICTATE.contains("Start dictation"))
    }

    @Test
    fun scratchpadHintLeavesOnceThereIsTextOrARecording() {
        assertEquals("Tap Dictate and start talking.", DictateCopy.HINT)
        // Gateway users upload audio, so the hint must not promise otherwise.
        assertFalse(DictateCopy.HINT.contains("uploaded"))
        assertTrue(showScratchpadHint("", DictationPhase.IDLE))
        assertFalse(showScratchpadHint("hello", DictationPhase.IDLE))
        assertFalse(showScratchpadHint("", DictationPhase.LISTENING))
        assertFalse(showScratchpadHint("", DictationPhase.TRANSCRIBING))
        assertTrue(showScratchpadHint("", DictationPhase.FAILED))
    }

    @Test
    fun theModelChipSaysDownloadingWhileOneIsOnItsWay() {
        val local = VocaPhoneSettings(localTranscriptionEnabled = true)
        assertEquals(DictateCopy.DOWNLOADING, dictateModelChipLabel(local, downloading = "parakeet-unified-0.6b-en"))
        assertEquals(DictateCopy.NO_MODEL, dictateModelChipLabel(local, downloading = null))
    }

    @Test
    fun `the scratchpad takes only a finished transcript dictated for it`() {
        val ready = DictationState(phase = DictationPhase.READY_TO_INSERT, transcript = "Hello.", forScratchpad = true)
        assertTrue(scratchpadTakes(ready))
        assertFalse(scratchpadTakes(ready.copy(forScratchpad = false)))
        assertFalse(scratchpadTakes(ready.copy(transcript = null)))
        // Already typed into the pad by the keyboard.
        assertFalse(scratchpadTakes(ready.copy(phase = DictationPhase.INSERTED)))
        assertFalse(showDictateStatus(DictationPhase.READY_TO_INSERT))
    }

    @Test
    fun `a dictation is the scratchpad's by where it started`() {
        fun isPads(source: DictationSource, focused: Boolean = true, field: String? = "app") =
            isForScratchpad(source, focused, fieldPackage = field, ownPackage = "app")
        assertTrue(isPads(DictationSource.COMPANION_APP, focused = false, field = null))
        assertTrue(isPads(DictationSource.IME))
        // Another field of the app's, such as History's search.
        assertFalse(isPads(DictationSource.IME, focused = false))
        // The pad keeps its focus behind another app.
        assertFalse(isPads(DictationSource.IME, field = "other"))
        assertFalse(isPads(DictationSource.IME, field = null))
        assertFalse(isPads(DictationSource.FLOATING))
    }
}
