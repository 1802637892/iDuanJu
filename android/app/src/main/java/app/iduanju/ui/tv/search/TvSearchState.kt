package app.iduanju.ui.tv.search

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import app.iduanju.IdjApp
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.ui.tv.source.TvSource
import app.iduanju.ui.tv.source.TvSourceRepo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext

/** 搜索页状态：查询串、秒选片源、联想、结果与热搜；返回时原样保留（开发说明 §4 第 8 条）。 */
class TvSearchState : ViewModel() {
    var query by mutableStateOf("")
    var sourceId by mutableStateOf<String?>(null)
    val items = mutableStateListOf<HGSeries>()
    var loading by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var hot by mutableStateOf<List<HGSeries>>(emptyList())
    var suggestions by mutableStateOf<List<HGSeries>>(emptyList())
    var isEditing by mutableStateOf(false)
    private var generation = 0

    /** 当前秒选的片源；null 表示「全站并发」。 */
    fun activeSource(sources: List<TvSource>): TvSource? = sources.firstOrNull { it.id == sourceId }

    /** 热搜榜：取第一个有榜单的片源的第一页，作为「搜索发现」与「搜索实时排行」的数据。 */
    suspend fun loadHot() {
        val source = TvSourceRepo.enabled().firstOrNull { it.boards.isNotEmpty() } ?: run { hot = emptyList(); return }
        val board = source.boards.first()
        hot = withContext(Dispatchers.IO) { runCatching { source.rank(board.id).items }.getOrDefault(emptyList()) }.take(HOT_LIMIT)
    }

    /** 输入过程中的联想（PluginVideo.suggestions）；没有选定片源时问第一个片源。 */
    suspend fun loadSuggestions(sources: List<TvSource>) {
        val keyword = query.trim()
        if (keyword.isEmpty()) { suggestions = emptyList(); return }
        val source = activeSource(sources) ?: sources.firstOrNull() ?: return
        suggestions = source.suggestions(keyword).take(SUGGEST_LIMIT)
    }

    /** 全站并发或选定片源搜索；结果去重后按顺序展示。 */
    suspend fun search(sources: List<TvSource>) {
        val keyword = query.trim()
        val mine = ++generation
        error = null
        if (keyword.isEmpty()) { items.clear(); loading = false; return }
        loading = true
        val targets = activeSource(sources)?.let { listOf(it) } ?: sources
        val result = coroutineScope {
            targets.map { s -> async { runCatching { withContext(Dispatchers.IO) { s.search(keyword) } }.getOrNull() } }.awaitAll()
        }
        if (mine != generation) return
        val seen = HashSet<String>()
        items.clear()
        result.flatMap { it?.items.orEmpty() }.filter { seen.add(it.seriesId) }.take(RESULT_LIMIT).forEach { items.add(it) }
        loading = false
    }

    /** 从结果或历史进入详情时记入搜索历史（原型 openResult）。 */
    fun rememberQuery() { IdjApp.instance.library.addSearch(query) }

    fun selectSource(id: String?) { sourceId = id }

    private companion object {
        const val HOT_LIMIT = 23
        const val SUGGEST_LIMIT = 8
        const val RESULT_LIMIT = 120
    }
}
