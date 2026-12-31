package com.workspacepilot.app.tablet

import com.workspacepilot.app.phone.background.BackgroundPolicy
import org.junit.Assert.assertEquals
import org.junit.Test

class TabletCapabilitiesTest {
    @Test
    fun recommendsConcurrencyBasedOnRamTier() {
        assertEquals(1, TabletCapabilitiesPlugin.recommendedEngineConcurrency(8))
        assertEquals(2, TabletCapabilitiesPlugin.recommendedEngineConcurrency(12))
        assertEquals(2, TabletCapabilitiesPlugin.recommendedEngineConcurrency(16))
    }

    @Test
    fun parsesXiaomiPad8ProThreeByTwoVirtualDisplayPresets() {
        val full = BackgroundPolicy.Viewport.parse("tablet_3_2")
        val compact = BackgroundPolicy.Viewport.parse("tablet_3_2_compact")
        assertEquals(BackgroundPolicy.Viewport.TABLET_3_2, full)
        assertEquals(1440, full?.width)
        assertEquals(960, full?.height)
        assertEquals(BackgroundPolicy.Viewport.TABLET_3_2_COMPACT, compact)
        assertEquals(1080, compact?.width)
        assertEquals(720, compact?.height)
    }
}
