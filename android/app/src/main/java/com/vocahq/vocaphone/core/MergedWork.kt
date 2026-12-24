package com.vocahq.vocaphone.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch

/**
 * Runs [work] once per [request], one run at a time. Requests that arrive
 * while a run is under way share the single run that follows it, so the last
 * run always starts after the last request.
 */
internal class MergedWork(scope: CoroutineScope, private val work: suspend () -> Unit) {
    private val requests = Channel<Unit>(Channel.CONFLATED)

    init {
        scope.launch { for (request in requests) work() }
    }

    fun request() {
        requests.trySend(Unit)
    }
}
