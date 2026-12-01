package com.vocahq.vocaphone.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class DictateLayoutTest {

    @Test
    fun theScratchpadTakesWhatTheHeaderLeaves() {
        // A 1080 x 2400 phone at 420 dpi: the region under the app bar, less
        // two rows of chips and the gap. The pad ends where the region does,
        // so its Copy / Share / Clear row is on screen.
        assertEquals(1_200, scratchpadFillHeight(available = 1_500, header = 300, minimum = 473))
    }

    @Test
    fun aTallHeaderLeavesTheMinimumAndTheColumnScrolls() {
        // Font scale 1.5 in landscape: the header alone is taller than the
        // region, so the pad keeps its minimum and the column grows past it.
        assertEquals(473, scratchpadFillHeight(available = 700, header = 600, minimum = 473))
        assertEquals(473, scratchpadFillHeight(available = 700, header = 900, minimum = 473))
    }

    @Test
    fun aTabletGetsAllTheRoomItHas() {
        assertEquals(3_100, scratchpadFillHeight(available = 3_400, header = 300, minimum = 473))
    }
}
