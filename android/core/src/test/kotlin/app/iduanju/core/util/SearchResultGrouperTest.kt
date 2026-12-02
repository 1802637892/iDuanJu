package app.iduanju.core.util

import app.iduanju.core.hongguo.HGSeries
import org.junit.Assert.*
import org.junit.Test

class SearchResultGrouperTest {
    @Test
    fun normalizeStripsQualityNoiseAndPreservesSeason() {
        assertEquals(
            SearchResultGrouper.normalizeTitle("庆余年（HD国语）"),
            SearchResultGrouper.normalizeTitle("庆余年 4K"),
        )
        assertEquals(
            SearchResultGrouper.normalizeTitle("庆余年 第二季 [1080P]"),
            SearchResultGrouper.normalizeTitle("庆余年第2季"),
        )
        assertEquals(
            SearchResultGrouper.normalizeTitle("庆余年 S2"),
            SearchResultGrouper.normalizeTitle("庆余年第二季"),
        )
        assertNotEquals(
            SearchResultGrouper.normalizeTitle("庆余年第一季"),
            SearchResultGrouper.normalizeTitle("庆余年第二季"),
        )
    }

    @Test
    fun groupRanksPinnedAndCompletePrimaryAndPreservesOrder() {
        val a = HGSeries(seriesId = "p.srcA:1", title = "庆余年（HD）", cover = "", episodeCount = 30)
        val b = HGSeries(seriesId = "p.srcB:2", title = "庆余年 4K", cover = "https://img.example.com/1.jpg", episodeCount = 46)
        val c = HGSeries(seriesId = "p.srcC:3", title = "庆余年第二季", cover = "https://img.example.com/2.jpg", episodeCount = 36)

        val groups = SearchResultGrouper.group(
            items = listOf(a, b, c),
            sourceOf = { SearchResultGrouper.inferSourceId(it.seriesId) },
            pinnedSourceIds = setOf("plugin:srcB"),
        )
        assertEquals(2, groups.size)
        assertEquals(2, groups[0].sourceCount)
        assertEquals("p.srcB:2", groups[0].primary.seriesId)
        assertEquals(1, groups[1].sourceCount)
        assertEquals("p.srcC:3", groups[1].primary.seriesId)
    }
}
