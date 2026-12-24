package com.vocahq.vocaphone.dictation

import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * Inserts a dictation and records what came of it, as one step to a cancel.
 *
 * A cancel that arrives before the text is written stops it, so nothing is
 * typed: [insert] calls the check it is handed once it has nothing left to wait
 * for, and the check throws. One that arrives later is too late to take the text back -- an editor is
 * still being asked whether it kept it -- so the outcome is recorded anyway,
 * and text in the field is never missing from History.
 */
internal suspend fun <R> insertThenRecord(
    insert: suspend (checkWanted: () -> Unit) -> R,
    finished: (R) -> Unit,
    record: suspend (R) -> Unit,
): R {
    val dictation = currentCoroutineContext()
    return withContext(NonCancellable) {
        val result = insert { dictation.ensureActive() }
        finished(result)
        record(result)
        result
    }
}
