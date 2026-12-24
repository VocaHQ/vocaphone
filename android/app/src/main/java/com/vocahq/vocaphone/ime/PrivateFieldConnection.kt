package com.vocahq.vocaphone.ime

import android.view.inputmethod.ExtractedText
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputConnection
import android.view.inputmethod.SurroundingText
import com.vocahq.vocaphone.core.ImeInputPolicy

/**
 * The connection to a password or PIN field: types into it, and answers every
 * request for its text with "nothing" without asking the app.
 *
 * The service hands this out as its `currentInputConnection`, so code that
 * reads a field cannot forget to check what kind it is.
 */
internal class PrivateFieldConnection(val field: InputConnection) : InputConnection by field {
    override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence? = null
    override fun getTextAfterCursor(n: Int, flags: Int): CharSequence? = null
    override fun getSelectedText(flags: Int): CharSequence? = null
    override fun getSurroundingText(beforeLength: Int, afterLength: Int, flags: Int): SurroundingText? = null
    override fun getExtractedText(request: ExtractedTextRequest?, flags: Int): ExtractedText? = null

    companion object {
        /** [connection] as the keyboard may use it in a field of [inputType]; [last] is reused if it still fits. */
        fun guard(connection: InputConnection?, inputType: Int, last: InputConnection? = null): InputConnection? = when {
            connection == null || !ImeInputPolicy.isSensitive(inputType) -> connection
            last is PrivateFieldConnection && last.field === connection -> last
            else -> PrivateFieldConnection(connection)
        }
    }
}
