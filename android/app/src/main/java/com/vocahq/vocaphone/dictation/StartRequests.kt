package com.vocahq.vocaphone.dictation

import kotlinx.coroutines.Job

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

    /** A ticket, or null while another start is waiting: that is the same request again. */
    fun join(): Any? = synchronized(lock) { if (waiting != null) null else Any().also { waiting = it } }

    /** Gives the ticket up for the slot. False when it was withdrawn. */
    fun claim(ticket: Any): Boolean = synchronized(lock) {
        (waiting === ticket).also { if (it) waiting = null }
    }

    /** Whether a start was waiting. */
    fun withdraw(): Boolean = synchronized(lock) { (waiting != null).also { waiting = null } }
}
