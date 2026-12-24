package com.vocahq.vocaphone.audio

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicLong

/** What a WAV has to hold before it is worth transcribing. */
object UsableRecording {
    /** Below this, there is nothing a model could usefully transcribe. */
    const val MINIMUM_MILLIS = 300L

    fun millisOf(samples: Long): Long = samples * 1_000 / CaptureFormat.SAMPLE_RATE

    /**
     * Whether [wav] is long enough, and more than the zeros of a taken
     * microphone. Throws when it could not be read, which is not an answer.
     */
    @Throws(IOException::class)
    fun isWorthKeeping(wav: File): Boolean {
        val samples = (wav.length() - WavWriter.HEADER_BYTES) / CaptureFormat.BYTES_PER_SAMPLE
        return millisOf(samples) >= MINIMUM_MILLIS && heardSomething(wav)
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

/** Where a dictation's samples are written: its WAV. */
interface PcmSink : AutoCloseable {
    fun write(samples: ShortArray, count: Int = samples.size)
}

/**
 * A dictation's WAV as it is written, and whether it holds everything heard.
 *
 * A file that cannot be opened or written -- a full disk, most often -- does
 * not end the dictation: the file keeps what it has, and a copy streamed to a
 * model or a gateway meanwhile can still be whole. Nothing is written after the
 * first failure, so the file is always the start of the recording and never has
 * a hole in it.
 *
 * [onIncomplete] is called there and then, on whichever thread found out: a
 * session still free to leave the rest to the file must hear that there is no
 * whole file before it reads another frame.
 */
internal class DictationRecording(
    private val onIncomplete: () -> Unit = {},
    open: () -> PcmSink,
) : AutoCloseable {
    private val capturedSamples = AtomicLong()

    @Volatile
    private var writeFailed = false

    private val sink: PcmSink? = try {
        open()
    } catch (_: IOException) {
        writeFailed = true
        onIncomplete()
        null
    }

    /** A frame could not be queued for the file, so no later one may be written. */
    @Volatile
    var framesLost = false
        private set

    /** The file holds only the start of what was said. */
    val incomplete: Boolean get() = writeFailed || framesLost

    /** How long the microphone was heard, whatever the file holds of it. */
    val capturedMillis: Long get() = UsableRecording.millisOf(capturedSamples.get())

    /** [afterLoss] marks a frame queued once [framesLost]: it is counted, not written. */
    fun append(frame: ShortArray, afterLoss: Boolean = false) {
        capturedSamples.addAndGet(frame.size.toLong())
        if (writeFailed || afterLoss) return
        try {
            sink?.write(frame)
        } catch (_: IOException) {
            writeFailed = true
            onIncomplete()
        }
    }

    /** [frame] could not be queued. Those already queued for [append] are still written. */
    fun lose(frame: ShortArray) {
        framesLost = true
        onIncomplete()
        capturedSamples.addAndGet(frame.size.toLong())
    }

    /**
     * Whether to stop listening: the file has stopped growing and nothing else
     * keeps all of what is being said. While something does, the dictation
     * carries on and that copy becomes the recording.
     */
    fun nothingKeepsIt(anotherCopyKept: () -> Boolean): Boolean = incomplete && !anotherCopyKept()

    override fun close() {
        sink?.close()
    }
}
