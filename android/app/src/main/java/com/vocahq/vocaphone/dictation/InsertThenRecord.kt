package com.vocahq.vocaphone.dictation

import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * Inserts a dictation and records what came of it, as one step to a cancel.
 *
 * A cancel that arrives before [insert] begins stops it, so nothing is typed.
 * One that arrives later is too late to take the text back -- an editor is
 * still being asked whether it kept it -- so the outcome is recorded anyway,
 * and text in the field is never missing from History.
 *
 * [on] is the inserter's own dispatcher: the last look for a cancel is there,
 * with nothing left to wait for between it and [insert].
 */
internal suspend fun <R> insertThenRecord(
    on: CoroutineContext,
    insert: suspend () -> R,
    finished: (R) -> Unit,
    record: suspend (R) -> Unit,
): R {
    val dictation = currentCoroutineContext()
    return withContext(NonCancellable) {
        val result = withContext(on) {
            dictation.ensureActive()
            insert()
        }
        finished(result)
        record(result)
        result
    }
}
