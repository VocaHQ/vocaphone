package com.vocahq.vocaphone.local

import com.vocahq.vocaphone.core.TranscriptionQuality

/** What the phone has to decode with while its microphone is open. */
internal data class DecodeCapacity(
    val totalRamGB: Long,
    /** Each core's peak clock, zero for one that does not say. */
    val coreMaxKHz: List<Int>,
    /** `Build.VERSION.MEDIA_PERFORMANCE_CLASS`, zero when undeclared. */
    val performanceClass: Int,
) {
    /**
     * Counted by clock rather than by [WhisperCpuConfig.performanceCoreCount]'s
     * ratio: on a budget phone whose cores all run near 2 GHz that ratio calls
     * every one of them a performance core.
     */
    val fastCores: Int get() = coreMaxKHz.count { it >= FAST_CORE_KHZ }

    private companion object {
        /** Between the slowest big cores worth counting (Tensor's 2.25 GHz) and efficiency cores. */
        const val FAST_CORE_KHZ = 2_200_000
    }
}

private const val WHILE_RECORDING_MIN_RAM_GB = 8L
private const val WHILE_RECORDING_MIN_FAST_CORES = 4

/** Android 12's media performance class, the bar the first-run pick sets for Whisper Small. */
private const val WHILE_RECORDING_SMALL_MIN_CLASS = 31

/**
 * Whether "Transcribe while recording" is on for someone who never touched it.
 *
 * A capacity estimate, not a measurement: decoding at every pause costs heat
 * and battery, and a phone that cannot keep up gains nothing for it. So it is
 * Whisper only (sherpa already decodes during the recording), Tiny and Base on
 * a phone with the memory and the cores, Small only on one that also declares a
 * performance class, and never with the wider search or a translation, whose
 * chunks would be translated without each other. A phone that does not publish
 * its clocks stays off.
 */
internal fun transcribesWhileRecordingByDefault(
    model: LocalModelDescriptor,
    quality: TranscriptionQuality,
    translateTo: String,
    phone: DecodeCapacity,
): Boolean {
    if (model.engine != LocalModelEngine.WHISPER) return false
    if (quality == TranscriptionQuality.ACCURATE || translateTo.isNotEmpty()) return false
    if (phone.totalRamGB < WHILE_RECORDING_MIN_RAM_GB) return false
    if (phone.fastCores < WHILE_RECORDING_MIN_FAST_CORES) return false
    return when (whisperClass(model.id)) {
        1, 2 -> true
        3 -> phone.performanceClass >= WHILE_RECORDING_SMALL_MIN_CLASS
        else -> false
    }
}
