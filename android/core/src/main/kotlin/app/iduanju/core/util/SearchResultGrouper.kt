package app.iduanju.core.util

import app.iduanju.core.hongguo.HGSeries
import java.text.Normalizer

/**
 * Pure client-side title normalizer & multi-source search grouper.
 * Shared across Android search results and JVM unit tests (matches iOS/Desktop behavior).
 */
object SearchResultGrouper {
    data class Group(
        val key: String,
        val items: List<HGSeries>,
    ) {
        val primary: HGSeries get() = items.first()
        val sourceCount: Int get() = items.size
    }

    private val bracketNoiseRe = Regex("""[\(\[\{【（]([^)\]}】）]{1,18})[\)\]\}】）]""")
    private val innerNoiseRe = Regex(
        """^(?:hd|bd|4k|8k|1080p|720p|480p|tc|ts|cam|web[- ]?dl|bluray|dvd|uhd|hdr|dolby|国语|粤语|英语|日语|韩语|原声|双语|中字|中英双字|中英字幕|繁中|简中|高清|超清|蓝光|标清|全集|完结|已完结|全\d+集|更新至?\d+集|第\d+集|未删减|删减版|完整版|抢先版|修复版|导演剪辑版|剧场版|纯享版|解说|[\s·/／\-_|,，]+)+$""",
        RegexOption.IGNORE_CASE,
    )
    private val trailingNoiseRe = Regex(
        """(?:[\s\-_/·]+(?:hd|bd|4k|1080p|720p|tc|ts|国语|粤语|双语|中字|高清|超清|蓝光|全集|完结|未删减|抢先版|完整版|更新至?\d+集|全\d+集))+$""",
        RegexOption.IGNORE_CASE,
    )
    private val seasonZhRe = Regex("""第([一二三四五六七八九十百\d]+)([季部])""")
    private val seasonEnRe = Regex("""(?:^|[\s\-_])(?:season\s*|s)0?(\d{1,2})(?=$|[\s\-_])""", RegexOption.IGNORE_CASE)
    private val nonAlnumRe = Regex("""[^\p{L}\p{N}]+""")

    private fun parseSeasonNumber(raw: String): Int? {
        raw.toIntOrNull()?.let { return it }
        val digits = mapOf(
            '零' to 0, '一' to 1, '二' to 2, '两' to 2, '三' to 3,
            '四' to 4, '五' to 5, '六' to 6, '七' to 7, '八' to 8, '九' to 9,
        )
        if (raw == "十") return 10
        if ('十' in raw) {
            val parts = raw.split('十')
            val tens = if (parts[0].isEmpty()) 1 else (digits[parts[0][0]] ?: 1)
            val ones = if (parts.size > 1 && parts[1].isNotEmpty()) (digits[parts[1][0]] ?: 0) else 0
            return tens * 10 + ones
        }
        return raw.firstOrNull()?.let { digits[it] }
    }

    fun normalizeTitle(raw: String): String {
        val base = raw.trim()
        if (base.isEmpty()) return ""
        var s = Normalizer.normalize(base, Normalizer.Form.NFKC).lowercase()

        s = bracketNoiseRe.replace(s) { m ->
            val inner = m.groupValues[1].trim()
            if (inner.isNotEmpty() && innerNoiseRe.matches(inner)) " " else m.value
        }

        s = trailingNoiseRe.replace(s, "")

        s = seasonZhRe.replace(s) { m ->
            val n = parseSeasonNumber(m.groupValues[1])
            val unit = m.groupValues[2]
            if (n != null) "第${n}${unit}" else m.value
        }

        s = seasonEnRe.replace(s) { m ->
            val n = m.groupValues[1].toIntOrNull()
            if (n != null && n > 0) "第${n}季" else m.value
        }

        val cleaned = nonAlnumRe.replace(s, "")
        return cleaned.ifEmpty { base.lowercase() }
    }

    fun group(
        items: List<HGSeries>,
        sourceOf: (HGSeries) -> String = { inferSourceId(it.seriesId) },
        pinnedSourceIds: Set<String> = emptySet(),
    ): List<Group> {
        val order = ArrayList<String>()
        val buckets = LinkedHashMap<String, MutableList<HGSeries>>()
        val seenIds = HashMap<String, MutableSet<String>>()

        for (item in items) {
            val key = normalizeTitle(item.title)
            val list = buckets.getOrPut(key) {
                order += key
                seenIds[key] = HashSet()
                ArrayList()
            }
            if (seenIds[key]!!.add(item.seriesId)) {
                list += item
            }
        }

        return order.mapNotNull { key ->
            val list = buckets[key] ?: return@mapNotNull null
            if (list.isEmpty()) return@mapNotNull null
            val ranked = list.withIndex().sortedWith(
                compareByDescending<IndexedValue<HGSeries>> { sourceOf(it.value) in pinnedSourceIds }
                    .thenByDescending { it.value.cover.isNotEmpty() }
                    .thenByDescending { it.value.episodeCount }
                    .thenBy { it.index },
            ).map { it.value }
            Group(key = key, items = ranked)
        }
    }

    fun inferSourceId(seriesId: String): String = when {
        seriesId.startsWith("p.") -> "plugin:" + seriesId.removePrefix("p.").substringBefore(':')
        seriesId.startsWith("cms.") -> "cms:" + seriesId.removePrefix("cms.").substringBefore(':')
        seriesId.contains(":") -> seriesId.substringBefore(':')
        else -> ""
    }
}
