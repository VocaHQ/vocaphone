package com.vocahq.vocaphone.ime

import android.text.InputType

/** What the keyboard reads of the field, and when it has to. Pure, so the rules can be tested. */
internal object EditorReads {
    /**
     * One `getSurroundingText` answer as before, selected and after. Null when
     * its selection does not fit its text, which some editors send.
     */
    fun split(text: CharSequence, selectionStart: Int, selectionEnd: Int): EditorTextWindow? {
        val start = minOf(selectionStart, selectionEnd)
        val end = maxOf(selectionStart, selectionEnd)
        if (start < 0 || end > text.length) return null
        return EditorTextWindow(
            before = text.substring(0, start),
            after = text.substring(end),
            selected = text.substring(start, end),
            hasSelection = start != end,
        )
    }

    /**
     * Whether the keyboard may look at the field's text at all: never in a
     * password or PIN, nor with suggestions off. Every read of the text around
     * the cursor asks this or stands behind something that does.
     */
    fun mayReadText(editor: KeyboardEditorConfig, suggestionsEnabled: Boolean): Boolean =
        suggestionsEnabled && !editor.sensitive

    /**
     * Whether [before], cut at [limit] characters, is too little to tell a
     * sentence start: nothing in it but spaces and opening quotes, which looks
     * the same as the start of the field.
     */
    fun capsNeedMoreText(before: CharSequence, limit: Int): Boolean =
        before.length >= limit && before.all {
            it.isWhitespace() || it == '"' || it == '\'' || it.category == CharCategory.START_PUNCTUATION
        }

    /**
     * Whether a selection update calls for reading the text again. Not for the
     * echo of the keyboard's own letter while a word is composing: the strip
     * works from the composing word, and the read when the word ends covers
     * the rest. Learning from corrections and Writing check follow every edit.
     */
    fun neededAfterUpdate(ownEdit: Boolean, composing: Boolean, learning: Boolean, writing: Boolean): Boolean =
        !(ownEdit && composing) || learning || writing

    /**
     * The caps mode a field opens with, worked out from what it handed over
     * with the connection. Many editors leave `initialCapsMode` at 0 even at
     * the start of a sentence, so 0 is checked against the text before the
     * cursor. Null when there is no telling without asking the editor.
     */
    fun startingCapsMode(
        initialCapsMode: Int,
        inputType: Int,
        textBefore: CharSequence?,
        limit: Int,
        capsModeAt: (CharSequence) -> Int,
    ): Int? = when {
        initialCapsMode != 0 -> initialCapsMode
        inputType and CAPS_FLAGS == 0 -> 0
        textBefore != null && !capsNeedMoreText(textBefore, limit) -> capsModeAt(textBefore)
        else -> null
    }

    private const val CAPS_FLAGS = InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or
        InputType.TYPE_TEXT_FLAG_CAP_WORDS or
        InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
}
