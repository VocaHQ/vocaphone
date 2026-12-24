package com.vocahq.vocaphone.ui

import android.animation.ValueAnimator
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableFloatState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer

private const val PAGE_FADE_MILLIS = 150

/** Not zero: Compose drops a fully transparent layer from the TalkBack tree. */
private const val PAGE_FADE_FROM = 0.01f

/** How far a page shrinks at the end of a back swipe. */
private const val BACK_SHRINK = 0.06f

/**
 * Fades a new [page] in, and shrinks the current one a little under a back
 * swipe. Only the arriving page is ever composed: a cross-fade would keep two
 * alive, and with them two sets of effects, back handlers and text focus.
 * Everything here is a layer property, so no page recomposes for it. The
 * first page, and every page with animations turned off, is simply there;
 * [page] is null until it is known which page that is.
 */
@Composable
internal fun PageMotion(page: Any?, backProgress: MutableFloatState, content: @Composable () -> Unit) {
    val fade = remember { Animatable(1f) }
    var shown by remember { mutableStateOf(page) }
    LaunchedEffect(page) {
        if (shown == page) return@LaunchedEffect
        val first = shown == null
        shown = page
        if (first || !ValueAnimator.areAnimatorsEnabled()) {
            fade.snapTo(1f)
            return@LaunchedEffect
        }
        fade.snapTo(PAGE_FADE_FROM)
        fade.animateTo(1f, tween(PAGE_FADE_MILLIS))
    }
    Box(
        Modifier.graphicsLayer {
            alpha = when {
                !ValueAnimator.areAnimatorsEnabled() -> 1f
                shown != null && shown != page -> PAGE_FADE_FROM
                else -> fade.value
            }
            val scale = 1f - BACK_SHRINK * backProgress.floatValue
            scaleX = scale
            scaleY = scale
        },
    ) { content() }
}

/** A BackHandler that reports the back swipe to [PageMotion] while it is under way. */
@Composable
internal fun PageBackHandler(enabled: Boolean = true, progress: MutableFloatState, onBack: () -> Unit) {
    val currentOnBack by rememberUpdatedState(onBack)
    PredictiveBackHandler(enabled) { events ->
        val moves = ValueAnimator.areAnimatorsEnabled()
        try {
            events.collect { if (moves) progress.floatValue = it.progress }
            currentOnBack()
        } finally {
            progress.floatValue = 0f
        }
    }
}
