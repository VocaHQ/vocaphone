package com.vocahq.vocaphone.ime

import android.view.inputmethod.InputConnection
import com.vocahq.vocaphone.core.InsertionFit
import com.vocahq.vocaphone.core.TextInsertion
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit

/**
 * One bounded context read at each boundary per finished dictation, never per key.
 *
 * [composingActive] is whether the keyboard still owns a composing region in
 * the editor. `commitText` replaces that region, so a half-typed "hel" left
 * there when the mic was tapped would be overwritten by the transcript. It is
 * finished first, inside the same batch, so the editor reports one selection
 * change for the whole edit. When it is false the IPC is skipped.
 *
 * [selectionStart] and [selectionEnd] are the editor's last reported selection
 * (from onUpdateSelection, so no extra read). Several editors collapse a
 * highlight when composing is finished, which would drop the transcript at the
 * caret instead of replacing the selected text; a range selection is put back
 * before the commit, as cycleSelectionCase does.
 */
internal fun commitDictation(
    connection: InputConnection,
    transcript: String,
    composingActive: Boolean,
    selectionStart: Int = -1,
    selectionEnd: Int = -1,
): Boolean = commitDictationText(connection, transcript, composingActive, selectionStart, selectionEnd) != null

/**
 * [commitDictation], returning the text as committed — the transcript with
 * the spacing added around it, fitted to its sentence when [fit] allows — or
 * null when the editor refused it.
 *
 * With [fit] and [readsContext] ([com.vocahq.vocaphone.core.ImeInputPolicy.allowsContextRead]),
 * the context read is [InsertionContextRead]: up to
 * [InsertionFit.BEFORE_LENGTH] characters before the cursor and
 * [InsertionFit.AFTER_LENGTH] after it, once, in memory, inside this batch.
 * Otherwise, or when that read fails or runs late, it is one character either
 * side, as it always was, and only [field]'s own rule applies: the text is a
 * new sentence.
 */
internal fun commitDictationText(
    connection: InputConnection,
    transcript: String,
    composingActive: Boolean,
    selectionStart: Int = -1,
    selectionEnd: Int = -1,
    collapseTo: Int = -1,
    fit: InsertionFit.Style? = null,
    field: InsertionFit.Field = InsertionFit.Field.UNKNOWN,
    readsContext: Boolean = false,
): String? {
    if (transcript.isBlank()) return null
    runCatching { connection.beginBatchEdit() }
    try {
        if (composingActive) {
            runCatching { connection.finishComposingText() }
            if (selectionStart >= 0 && selectionEnd >= 0 && selectionStart != selectionEnd) {
                runCatching { connection.setSelection(selectionStart, selectionEnd) }
            }
        }
        // A selection that is not the one the dictation was started over is
        // left alone: the transcript goes in at its end instead of over it.
        if (collapseTo >= 0) runCatching { connection.setSelection(collapseTo, collapseTo) }
        // These APIs return context outside the selection being replaced. Missing
        // context is allowed; editors that omit it should still accept dictation.
        val context = if (fit != null && readsContext) InsertionContextRead.read(connection) else null
        val prepared = if (context != null) {
            TextInsertion.preparedTranscript(transcript, context.before, context.after, field, fit)
        } else {
            val before = runCatching { connection.getTextBeforeCursor(1, 0)?.toString() }.getOrNull().orEmpty()
            val after = runCatching { connection.getTextAfterCursor(1, 0)?.toString() }.getOrNull().orEmpty()
            // No sentence to fit to: a new sentence, with only the field's own rule.
            val words = if (fit != null) InsertionFit.fit(transcript.trim(), null, null, field, fit) else transcript
            TextInsertion.preparedTranscript(words, before, after)
        }
        return prepared.takeIf { runCatching { connection.commitText(prepared, 1) }.getOrDefault(false) }
    } finally {
        runCatching { connection.endBatchEdit() }
    }
}

/**
 * The text a dictation lands between, read once at insertion to fit it to its
 * sentence ([InsertionFit]): at most [InsertionFit.BEFORE_LENGTH] characters
 * before the cursor and [InsertionFit.AFTER_LENGTH] after it. Held in memory
 * for the one commit and dropped; never logged, stored or sent.
 *
 * `getTextBeforeCursor` is a blocking Binder call into the app being typed
 * into, so the read runs on its own thread and is waited for at most
 * [TIMEOUT_MS], like the cursor read a dictation starts with. Late or failed
 * is null, and the commit falls back to the one-character read. The calls
 * queue behind the batch's earlier ones on the same connection, so the text is
 * the text after the composing region was finished and the selection placed.
 */
internal object InsertionContextRead {
    class Context(val before: String, val after: String)

    const val TIMEOUT_MS = 300L

    private val reader: ExecutorService by lazy {
        Executors.newSingleThreadExecutor { task ->
            Thread(task, "VocaPhoneInsertionContext").apply { isDaemon = true }
        }
    }

    fun read(connection: InputConnection, timeoutMillis: Long = TIMEOUT_MS): Context? {
        val pending: Future<Context?> = runCatching {
            reader.submit(
                Callable {
                    val before = connection.getTextBeforeCursor(InsertionFit.BEFORE_LENGTH, 0)
                    val after = connection.getTextAfterCursor(InsertionFit.AFTER_LENGTH, 0)
                    if (before == null || after == null) null else Context(before.toString(), after.toString())
                },
            )
        }.getOrNull() ?: return null
        return runCatching { pending.get(timeoutMillis, TimeUnit.MILLISECONDS) }
            .onFailure { failure ->
                pending.cancel(true)
                if (failure is InterruptedException) Thread.currentThread().interrupt()
            }
            .getOrNull()
    }
}

/**
 * Dictating over a selection: the transcript replaces it only if the editor
 * still has that same selection when the transcript arrives.
 */
internal object DictationSelection {
    data class Range(val start: Int, val end: Int, val text: String) {
        val isEmpty: Boolean get() = start == end
    }

    sealed interface Target {
        /** Commit as the editor stands: over the selection it still has, or at a plain cursor. */
        data object AsIs : Target

        /** Put the cursor at [position] first, leaving the selected text alone. */
        data class CollapseTo(val position: Int) : Target
    }

    /** The selection to remember when dictation starts, or null for a plain cursor. */
    fun remember(start: Int, end: Int, text: String?): Range? {
        if (start < 0 || end < 0 || start == end || text.isNullOrEmpty()) return null
        return Range(minOf(start, end), maxOf(start, end), text)
    }

    /**
     * Where the transcript goes, given the selection [remembered] at the start
     * and the one the editor has now ([current], read once at insert time).
     */
    fun target(remembered: Range?, current: Range?): Target = when {
        current == null || current.isEmpty -> Target.AsIs
        remembered != null && remembered == current -> Target.AsIs
        else -> Target.CollapseTo(current.end)
    }

    /**
     * As [target], from the editor's reported selection [start]..[end] and
     * its text as read ([text], null when the editor would not say). A
     * selection whose text cannot be read is never replaced: it might be one
     * the user made after the dictation started, so the transcript goes in at
     * its end instead.
     */
    fun target(remembered: Range?, start: Int, end: Int, text: String?): Target {
        if (start < 0 || end < 0 || start == end) return Target.AsIs
        val current = remember(start, end, text) ?: return Target.CollapseTo(maxOf(start, end))
        return target(remembered, current)
    }
}

/**
 * Taking back the last dictation this keyboard typed: only while exactly that
 * text is still right before the cursor, where it was put, with nothing
 * selected. Any edit since, by the user or the app, leaves it alone.
 */
internal object DictationUndo {
    /**
     * [before] is the text right before the cursor, read for the length of
     * the insertion; [cursor] the collapsed cursor the editor last reported,
     * or -1 when it has not.
     */
    fun matches(inserted: String, insertionStart: Int, before: String?, cursor: Int): Boolean {
        if (inserted.isEmpty() || before != inserted) return false
        return insertionStart < 0 || cursor < 0 || cursor == insertionStart + inserted.length
    }

    /**
     * What Undo should put back for a dictation that [replacesSelection]:
     * the selected text, only when it was read whole ([selectionLength] is
     * what the editor reported). Empty when nothing was replaced; null when
     * something was and Undo could not restore it faithfully.
     */
    fun replacedSelection(replacesSelection: Boolean, selectedText: String?, selectionLength: Int): String? {
        if (!replacesSelection) return ""
        return selectedText?.takeIf { it.isNotEmpty() && it.length == selectionLength }
    }
}
