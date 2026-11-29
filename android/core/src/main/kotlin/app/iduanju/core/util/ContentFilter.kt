package app.iduanju.core.util

/**
 * Host-side content rule applied to every plugin / 采集站 result (plugins cannot opt out):
 * anything tagged or titled as involving minors is dropped. 1:1 with iOS ContentFilter.
 */
object ContentFilter {
    val cjk = listOf()
    val latin = listOf()
    private val latinRegex = Regex("(?<![a-z0-9])(" + latin.joinToString("|") { Regex.escape(it).replace(" ", "\\E\\s+\\Q") } + ")(?![a-z0-9])", RegexOption.IGNORE_CASE)

    fun isBlocked(texts: List<String>): Boolean {
        for (t in texts) {
            if (t.isEmpty()) continue
            val s = t.replace('-', ' ').replace('_', ' ')
            if (cjk.any { s.contains(it, ignoreCase = true) }) return true
            if (latinRegex.containsMatchIn(s)) return true
        }
        return false
    }
}
