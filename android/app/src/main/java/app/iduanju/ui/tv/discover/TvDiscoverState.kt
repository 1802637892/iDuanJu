package app.iduanju.ui.tv.discover

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.iduanju.core.hongguo.HGPage
import app.iduanju.core.hongguo.HGPanel
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.ui.tv.source.TvSource

/** 找剧的两种模式（原型 MODES）。 */
enum class TvDiscoverMode(val id: String, val label: String) { Rank("rank", "榜单"), Filter("filter", "筛选找片") }

fun discoverTabKey(mode: TvDiscoverMode) = "discover:tab:${mode.id}"
fun discoverSourceKey(id: String) = "discover:source:$id"
fun discoverBoardKey(id: String) = "discover:board:$id"
fun discoverRankKey(sid: String) = "discover:rank:$sid"
fun discoverFilterKey(dimension: String, value: String) = "discover:filter:$dimension:${value.ifEmpty { "all" }}"
const val DISCOVER_FILTER_RESET_KEY = "discover:filter:reset"
const val DISCOVER_ALL_OPTION = "all"

/**
 * 找剧页状态：模式、片源、子榜、筛选条件与各面板的数据。返回时保留全部状态（开发说明 §4 第 8 条）。
 */
@Stable
class TvDiscoverState : androidx.lifecycle.ViewModel() {
    var mode by mutableStateOf(TvDiscoverMode.Rank)
    var sourceId by mutableStateOf<String?>(null)
    var boardId by mutableStateOf<String?>(null)
    val filters = mutableStateMapOf<String, String>()
    var rankItems by mutableStateOf<List<HGSeries>>(emptyList())
    var rankLoading by mutableStateOf(false)
    var rankError by mutableStateOf<String?>(null)
    var panel by mutableStateOf<HGPanel?>(null)
    var panelError by mutableStateOf<String?>(null)
    var filterItems by mutableStateOf<List<HGSeries>>(emptyList())
    var filterLoading by mutableStateOf(false)
    var filterError by mutableStateOf<String?>(null)
    private var loadGeneration = 0

    /** 当前片源与子榜；所选片源被停用或子榜不存在时回落到第一个。 */
    fun resolve(sources: List<TvSource>): TvSource? {
        val source = sources.firstOrNull { it.id == sourceId } ?: sources.firstOrNull() ?: return null
        sourceId = source.id
        val board = source.boards.firstOrNull { it.id == boardId } ?: source.boards.firstOrNull()
        boardId = board?.id
        return source
    }

    suspend fun loadRank(source: TvSource) {
        val board = boardId ?: return
        val generation = ++loadGeneration
        rankLoading = true
        rankError = null
        try {
            val page = source.rank(board)
            if (generation == loadGeneration) rankItems = page.items.distinctBy { it.seriesId }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            if (generation == loadGeneration) rankError = e.message ?: "加载失败"
        }
        if (generation == loadGeneration) rankLoading = false
    }

    suspend fun loadPanel(source: TvSource) {
        panelError = null
        try {
            val fresh = source.filterPanel(filters["genre"].orEmpty())
            panel = fresh
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            panelError = e.message ?: "加载失败"
        }
    }

    suspend fun loadFiltered(source: TvSource) {
        val ids = filters.values.filter { it.isNotEmpty() && it != DISCOVER_ALL_OPTION }
        filterLoading = true
        filterError = null
        try {
            val page = source.filteredList(ids)
            filterItems = page.items.distinctBy { it.seriesId }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            filterError = e.message ?: "加载失败"
        }
        filterLoading = false
    }

    fun selectFilter(dimension: String, value: String) {
        if (value == DISCOVER_ALL_OPTION) filters.remove(dimension) else filters[dimension] = value
    }

    /** 筛选面板的行；插件没有 filterPanel 时给一个空面板。 */
    fun rows(): List<app.iduanju.core.hongguo.HGFilterRow> = panel?.rows.orEmpty()

    fun panelPage(): HGPage = HGPage(filterItems, hasMore = false)
}
