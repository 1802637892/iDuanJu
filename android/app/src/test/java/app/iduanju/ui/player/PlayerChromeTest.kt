package app.iduanju.ui.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerChromeTest {
    @Test
    fun orientationToggleAlwaysEnabledForPhones() {
        assertTrue(canTogglePlayerOrientation(tablet = false, landscape = false, manualLandscape = null))
        assertTrue(canTogglePlayerOrientation(tablet = false, landscape = true, manualLandscape = null))
        assertTrue(canTogglePlayerOrientation(tablet = false, landscape = true, manualLandscape = true))
        assertTrue(canTogglePlayerOrientation(tablet = true, landscape = false, manualLandscape = null))
        assertTrue(canTogglePlayerOrientation(tablet = true, landscape = true, manualLandscape = true))
        assertFalse(canTogglePlayerOrientation(tablet = true, landscape = true, manualLandscape = null))
    }

    @Test
    fun portraitEpisodePillTextFormatsRegularShiftedAndQueued() {
        assertEquals("第 100/120 集", portraitEpisodePillText(queued = false, epIndex = 99, episodeEp = 100, total = 120, shifted = false))
        assertEquals("第 1/12 集", portraitEpisodePillText(queued = false, epIndex = 0, episodeEp = 13, total = 12, shifted = true))
        assertEquals("章节 12/200", portraitEpisodePillText(queued = true, epIndex = 11, episodeEp = null, total = 200, shifted = false))
        assertEquals("选集", portraitEpisodePillText(queued = false, epIndex = 0, episodeEp = 1, total = 1, shifted = false))
    }
}
