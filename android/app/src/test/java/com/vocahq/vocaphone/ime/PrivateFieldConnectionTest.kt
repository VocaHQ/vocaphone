package com.vocahq.vocaphone.ime

import android.text.InputType
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputConnection
import java.lang.reflect.Proxy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PrivateFieldConnectionTest {
    private val calls = mutableListOf<String>()

    /** An app that gives its text to anyone who asks. */
    private fun app(): InputConnection = Proxy.newProxyInstance(
        javaClass.classLoader,
        arrayOf(InputConnection::class.java),
    ) { _, method, _ ->
        calls += method.name
        when {
            method.returnType == Boolean::class.javaPrimitiveType -> true
            method.returnType == Int::class.javaPrimitiveType -> 0
            method.returnType == CharSequence::class.java -> "hunter2"
            else -> null
        }
    } as InputConnection

    private val secret = listOf(
        InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
        InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
        InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
        InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD,
    )

    @Test
    fun `no read of a password or PIN reaches the app`() {
        for (type in secret) {
            val field = PrivateFieldConnection.guard(app(), type)!!
            assertNull(field.getTextBeforeCursor(32, 0))
            assertNull(field.getTextAfterCursor(32, 0))
            assertNull(field.getSelectedText(0))
            assertNull(field.getSurroundingText(32, 32, 0))
            assertNull(field.getExtractedText(ExtractedTextRequest(), 0))
            assertEquals(emptyList<String>(), calls)
        }
    }

    @Test
    fun `typing still goes through`() {
        val field = PrivateFieldConnection.guard(app(), secret[0])!!
        assertTrue(field.commitText("x", 1))
        assertTrue(field.deleteSurroundingText(1, 0))
        assertTrue(field.setSelection(0, 0))
        assertEquals(listOf("commitText", "deleteSurroundingText", "setSelection"), calls)
    }

    @Test
    fun `other fields get the app's own connection, and a new field a new guard`() {
        val app = app()
        assertSame(app, PrivateFieldConnection.guard(app, InputType.TYPE_CLASS_TEXT))
        assertNull(PrivateFieldConnection.guard(null, secret[0]))
        val first = PrivateFieldConnection.guard(app, secret[0])
        assertSame(first, PrivateFieldConnection.guard(app, secret[0], first))
        assertNotSame(first, PrivateFieldConnection.guard(app(), secret[0], first))
        assertSame(app, PrivateFieldConnection.guard(app, InputType.TYPE_CLASS_TEXT, first))
    }
}
