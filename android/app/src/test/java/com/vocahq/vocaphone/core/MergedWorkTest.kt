package com.vocahq.vocaphone.core

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MergedWorkTest {

    @Test
    fun `requests during a run share the one run that follows it`() = runTest {
        val startedAt = mutableListOf<Long>()
        val work = MergedWork(backgroundScope) {
            startedAt += testScheduler.currentTime
            delay(100)
        }

        work.request()
        advanceTimeBy(50)
        repeat(5) { work.request() }
        advanceTimeBy(1_000)

        assertEquals(listOf(0L, 100L), startedAt)
    }

    @Test
    fun `a request after a run finished runs again`() = runTest {
        var runs = 0
        val work = MergedWork(backgroundScope) { runs++ }

        work.request()
        advanceTimeBy(1)
        work.request()
        advanceTimeBy(1)
        advanceUntilIdle()

        assertEquals(2, runs)
    }
}
