package com.vocahq.vocaphone.audio

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** What a WAV has to hold before it is worth transcribing. */
object UsableRecording {
    /** Below this, there is nothing a model could usefully transcribe. */
    const val MINIMUM_MILLIS = 300L

    fun millisOf(samples: Long): Long = samples * 1_000 / CaptureFormat.SAMPLE_RATE

    /** Whether [wav] is long enough, and more than the zeros of a taken microphone. */
    fun isWorthKeeping(wav: File): Boolean {
        val samples = (wav.length() - WavWriter.HEADER_BYTES) / CaptureFormat.BYTES_PER_SAMPLE
        return millisOf(samples) >= MINIMUM_MILLIS && runCatching { heardSomething(wav) }.getOrDefault(false)
    }

    private fun heardSomething(wav: File): Boolean = RandomAccessFile(wav, "r").use { file ->
        file.seek(WavWriter.HEADER_BYTES.toLong())
        val block = ByteArray(64 * 1024)
        var read = file.read(block)
        while (read > 0) {
            val samples = ShortArray(read / CaptureFormat.BYTES_PER_SAMPLE)
            ByteBuffer.wrap(block).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)
            if (SilentCapture.heardSomething(PcmConversion.peak(samples))) return true
            read = file.read(block)
        }
        false
    }
}

/**
 * A dictation's WAV as it is written, and whether it holds everything heard.
 *
 * A failed write -- a full disk, most often -- does not end the dictation: the
 * file keeps what it has, and a copy streamed to a model or a gateway
 * meanwhile can still be whole. Nothing is written after the first failure, so
 * the file is always the start of the recording and never has a hole in it.
 */
internal class DictationRecording(private val write: (ShortArray) -> Unit) {
    private var capturedSamples = 0L

    @Volatile
    private var writeFailed = false

    /** A frame never got here, so none after it may either: the file must not have a hole. */
    @Volatile
    var framesLost = false
        private set

    /** The file holds only the start of what was said. */
    val incomplete: Boolean get() = writeFailed || framesLost

    /** How long the microphone was heard, whatever the file holds of it. */
    val capturedMillis: Long get() = UsableRecording.millisOf(capturedSamples)

    fun append(frame: ShortArray) {
        capturedSamples += frame.size
        if (writeFailed) return
        try {
            write(frame)
        } catch (_: IOException) {
            writeFailed = true
        }
    }

    /** Those already queued for [append] are still written. */
    fun loseFrames() {
        framesLost = true
    }
}
