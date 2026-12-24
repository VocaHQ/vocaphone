package com.vocahq.vocaphone.dictation

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class InsertThenRecordTest {
    private val events = mutableListOf<String>()

    private fun TestScope.deliver() = launch {
        insertThenRecord<String>(
            on = StandardTestDispatcher(testScheduler),
            insert = {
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

        assertEquals(listOf("typed", "inserted logged at 250", "inserted recorded"), events)
    }

    @Test
    fun `a cancel while the editor is being asked still leaves a record`() = runTest {
        val delivery = deliver()
        advanceTimeBy(100)
        delivery.cancelAndJoin()

        assertEquals(listOf("typed", "inserted logged at 250", "inserted recorded"), events)
    }

    @Test
    fun `a cancel before insertion begins types nothing`() = runTest {
        // Cancelled by the work queued ahead of the inserter's own turn.
        val delivery = launch {
            val dictation = this
            launch { dictation.coroutineContext[kotlinx.coroutines.Job]?.cancel() }
            insertThenRecord(
                on = StandardTestDispatcher(testScheduler),
                insert = { events += "typed" },
                finished = { events += "logged" },
                record = { events += "recorded" },
            )
        }
        runCurrent()
        delivery.join()

        assertEquals(emptyList<String>(), events)
    }
}
