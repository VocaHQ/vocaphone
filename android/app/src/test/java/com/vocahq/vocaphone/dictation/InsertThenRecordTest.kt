package com.vocahq.vocaphone.dictation

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class InsertThenRecordTest {
    private val events = mutableListOf<String>()

    private fun TestScope.deliver() = launch {
        insertThenRecord<String>(
            insert = { checkWanted ->
                delay(300)
                checkWanted()
                events += "typed"
                delay(250)
                "inserted"
            },
            finished = { events += "$it logged at ${testScheduler.currentTime}" },
            record = {
                delay(100)
                events += "$it recorded"
            },
        )
    }

    @Test
    fun `insertion is logged before the record is worked out`() = runTest {
        deliver().join()

        assertEquals(listOf("typed", "inserted logged at 550", "inserted recorded"), events)
    }

    @Test
    fun `a cancel while the editor is being asked still leaves a record`() = runTest {
        val delivery = deliver()
        advanceTimeBy(400)
        delivery.cancelAndJoin()

        assertEquals(listOf("typed", "inserted logged at 550", "inserted recorded"), events)
    }

    @Test
    fun `a cancel while the field is still being read types nothing`() = runTest {
        val delivery = deliver()
        advanceTimeBy(100)
        delivery.cancelAndJoin()

        assertEquals(emptyList<String>(), events)
    }
}
