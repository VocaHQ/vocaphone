package com.vocahq.vocaphone.local

import com.vocahq.vocaphone.core.TranscriptionQuality
import com.vocahq.vocaphone.core.WordReplacements
import com.vocahq.vocaphone.settings.ModelIdleTimeout
import com.vocahq.vocaphone.settings.VocaPhoneSettings
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/** What asked for a model before any dictation did. */
enum class WarmTrigger {
    /** The keyboard came up in a field that takes dictation. Happens all day. */
    KEYBOARD,

    /** The app's own Dictate screen is in front. */
    DICTATE_SCREEN,

    /** A model or its settings were just chosen, or setup reached its last page. */
    MODEL_CHOICE,
}

/**
 * Whether a model may be loaded before a dictation asks for it. Someone who
 * chose to unload immediately, or after 30 seconds, asked for the memory back
 * rather than for speed, and a guess must not hold it against that.
 */
internal fun mayWarmAhead(timeout: ModelIdleTimeout): Boolean = when (timeout) {
    ModelIdleTimeout.IMMEDIATELY, ModelIdleTimeout.THIRTY_SECONDS -> false
    ModelIdleTimeout.TWO_MINUTES, ModelIdleTimeout.TEN_MINUTES, ModelIdleTimeout.WHILE_OPEN -> true
}

/** What a warm-up loads: the model and everything its recognizer is built with. */
internal data class WarmRequest(
    val modelID: String,
    val language: String,
    val quality: TranscriptionQuality,
    val translateTo: String,
    /** With [replacementTargets], decides whether Parakeet Unified is built for hotwords. */
    val vocabulary: String,
    val replacementTargets: List<String>,
) {
    companion object {
        /** What these settings would have loaded ahead, or null for nothing: the gateway, or a short timeout. */
        fun of(settings: VocaPhoneSettings): WarmRequest? {
            if (!settings.localTranscriptionEnabled || !mayWarmAhead(settings.modelIdleTimeout)) return null
            return WarmRequest(
                modelID = settings.localModelId.takeIf { it.isNotEmpty() } ?: return null,
                language = settings.effectiveLanguage.wireValue,
                quality = settings.transcriptionQuality,
                translateTo = settings.translationTarget,
                vocabulary = settings.whisperVocabulary,
                replacementTargets = WordReplacements.hintTargets(settings.replacements),
            )
        }
    }
}

/** After Android took the memory back, how long the keyboard waits before guessing again. */
internal const val EVICTION_COOLDOWN_MS = 5 * 60 * 1000L

/** Added for each keyboard load in a row that no dictation used. */
internal const val UNUSED_LOAD_COOLDOWN_MS = 10 * 60 * 1000L

internal const val MAX_UNUSED_LOAD_COOLDOWN_MS = 60 * 60 * 1000L

/**
 * When the loaded model is due to go, and when the keyboard may load it again.
 *
 * Time only, no engine: [LocalModelManager] owns the weights and the timer. The
 * clock has to stand still while the phone sleeps, as `delay` does, or a model
 * that slept through its time would be dropped just as the user came back.
 */
internal class EngineResidency(private val now: () -> Long) {
    private var dueAt = 0L

    /** The hold was started by a dictation, so one warm-up may still lengthen it. */
    private var afterDictation = false

    /** Loaded on a guess that no dictation has used yet. */
    private var unused = false
    private var unusedInARow = 0
    private var evictedUntil = Long.MIN_VALUE
    private var unusedUntil = Long.MIN_VALUE

    /** A dictation is using the engine. */
    @Synchronized
    fun claimed() {
        unused = false
        unusedInARow = 0
        unusedUntil = Long.MIN_VALUE
    }

    /** The last dictation ended; the engine stays [holdMs], or for good when negative. */
    @Synchronized
    fun dictationEnded(holdMs: Long) {
        dueAt = if (holdMs < 0) FOREVER else now() + holdMs
        afterDictation = true
        unused = false
    }

    /**
     * A warm-up found the engine in memory ([wasLoaded]) or just loaded it.
     *
     * A guess lasts [holdMs] and the keyboard coming up again does not renew
     * it, or a person who only types would keep the weights resident all day.
     * The hold after a dictation is lengthened once, and never shortened.
     */
    @Synchronized
    fun warmed(trigger: WarmTrigger, wasLoaded: Boolean, holdMs: Long) {
        when {
            // Past due and still here: an unload was overtaken by this load.
            !wasLoaded || dueAt <= now() -> {
                dueAt = now() + holdMs
                unused = true
            }
            afterDictation || trigger != WarmTrigger.KEYBOARD -> dueAt = maxOf(dueAt, now() + holdMs)
        }
        afterDictation = afterDictation && dueAt == FOREVER
    }

    /** How long until the engine is due to go, or negative for never. */
    @Synchronized
    fun remainingMs(): Long = if (dueAt == FOREVER) -1L else (dueAt - now()).coerceAtLeast(0)

    /** The engine went because its time ran out. */
    @Synchronized
    fun expired() {
        if (unused) {
            unusedInARow++
            unusedUntil = now() + (unusedInARow * UNUSED_LOAD_COOLDOWN_MS).coerceAtMost(MAX_UNUSED_LOAD_COOLDOWN_MS)
        }
        unused = false
        afterDictation = false
    }

    /** The engine went because Android asked for the memory. */
    @Synchronized
    fun evicted() {
        evictedUntil = now() + EVICTION_COOLDOWN_MS
        unused = false
        afterDictation = false
    }

    /**
     * Whether [trigger] may load an engine that is not in memory. Only the
     * keyboard waits: it comes up by itself all day, so it is what could
     * reload in a loop. The others are something the user just did.
     */
    @Synchronized
    fun mayLoad(trigger: WarmTrigger): Boolean =
        trigger != WarmTrigger.KEYBOARD || now() >= maxOf(evictedUntil, unusedUntil)

    private companion object {
        const val FOREVER = Long.MAX_VALUE
    }
}

/**
 * Frees native weights and forgets them as one step that a cancellation cannot
 * split.
 *
 * whisper.cpp frees on its own thread, so the caller suspends. Cancelled there
 * -- a dictation starting just as the idle unload ran -- it resumed with the
 * cancellation after the memory was gone and never reached [forget], and every
 * decode until the next reload failed with "Whisper context has been released".
 */
internal suspend fun releaseAndForget(release: suspend () -> Unit, forget: () -> Unit) =
    withContext(NonCancellable) {
        try {
            release()
        } finally {
            forget()
        }
    }
