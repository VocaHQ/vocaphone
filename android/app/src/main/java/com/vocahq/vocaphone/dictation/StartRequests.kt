package com.vocahq.vocaphone.dictation

import com.vocahq.vocaphone.core.DictationPhase
import com.vocahq.vocaphone.core.DictationState
import kotlinx.coroutines.ExperimentalForInheritanceCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Still running, or cancelled and not stopped yet. `isActive` is already false
 * for the second, while a native decode or a history write goes on.
 */
internal fun Job?.isUnfinished(): Boolean = this != null && !isCompleted

/**
 * Tells one tap delivered twice from two taps. A tap can reach
 * [DictationService] by its own start and again through
 * [DictationLauncherActivity], in either order and long after the dictation it
 * asked for was finished. Each tap takes an id, and only the latest, not yet
 * used and not withdrawn, may open the microphone.
 */
internal class StartRequests {
    private var latest = 0L
    private var open = false

    @Synchronized
    fun issue(): Long {
        open = true
        return ++latest
    }

    @Synchronized
    fun isOpen(id: Long): Boolean = open && id == latest

    /** [id] has started its dictation, or was given up. False if it already had. */
    @Synchronized
    fun use(id: Long): Boolean = isOpen(id).also { if (it) open = false }

    /** Finish or Cancel, sent before the last tap got as far as the service. */
    @Synchronized
    fun withdraw() {
        open = false
    }
}

/**
 * The one start that may wait for the dictation before it to stop. It holds a
 * ticket, and Finish or Cancel takes the ticket away: a button that was let go
 * must not open the microphone once the slot is free. Guarded by [lock], which
 * the claim of the slot and the finish signal share, so a release lands either
 * on the waiting start or on the dictation it became.
 */
internal class StartQueue(private val lock: Any) {
    private var waiting: Any? = null
    private val _starting = MutableStateFlow(false)

    /**
     * A start is waiting, or has the slot after waiting and the microphone is
     * not open yet. Nothing sets it but a start joining here, so it goes with
     * the request.
     */
    val starting: StateFlow<Boolean> = _starting.asStateFlow()

    /** A ticket, or null while another start is waiting: that is the same request again. */
    fun join(): Any? = synchronized(lock) {
        if (waiting != null) return null
        Any().also {
            waiting = it
            _starting.value = true
        }
    }

    /**
     * Takes the slot, for [ticket] or for a tap that never had to wait; that
     * one is then also what a start still waiting asked for. False when the
     * ticket was withdrawn.
     */
    fun claim(ticket: Any?): Boolean = synchronized(lock) {
        if (ticket != null && waiting !== ticket) return false
        waiting = null
        true
    }

    /** The dictation that took the slot is recording, or will not. */
    fun opened() = synchronized(lock) {
        if (waiting == null) _starting.value = false
    }

    /** Whether a start was waiting. */
    fun withdraw(): Boolean = synchronized(lock) {
        (waiting != null).also {
            waiting = null
            _starting.value = false
        }
    }
}

/** A start that has to wait shows as one, over anything but a dictation still at work. */
internal fun shownState(dictation: DictationState, starting: Boolean): DictationState =
    if (starting && !dictation.phase.isBusy) DictationState(phase = DictationPhase.STARTING) else dictation

/** The transcript a finished dictation is offering, until someone takes it. */
internal fun finishedTranscript(dictation: DictationState): String? =
    dictation.transcript.takeIf { dictation.phase == DictationPhase.READY_TO_INSERT }

/**
 * Gives the screen that takes a transcript its moment to do so. Bounded, since
 * nobody may be looking at it; History has the words either way.
 */
internal suspend fun awaitTranscriptTaken(dictation: StateFlow<DictationState>) {
    withTimeoutOrNull(TRANSCRIPT_TAKEN_MILLIS) { dictation.first { finishedTranscript(it) == null } }
}

internal const val TRANSCRIPT_TAKEN_MILLIS = 1_000L

/**
 * [shownState] of two flows. Its own class rather than `stateIn`, whose value
 * lags its sources: callers read [value] right after a change.
 */
@OptIn(ExperimentalForInheritanceCoroutinesApi::class)
internal class ShownDictationState(
    private val dictation: StateFlow<DictationState>,
    private val starting: StateFlow<Boolean>,
) : StateFlow<DictationState> {
    override val value: DictationState get() = shownState(dictation.value, starting.value)
    override val replayCache: List<DictationState> get() = listOf(value)

    override suspend fun collect(collector: FlowCollector<DictationState>): Nothing {
        combine(dictation, starting, ::shownState).distinctUntilChanged().collect(collector)
        awaitCancellation()
    }
}
