package app.iduanju.ui.tv.home

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.lifecycle.viewmodel.compose.viewModel
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.data.WatchProgress
import app.iduanju.ui.Routes
import app.iduanju.ui.home.BoardCache
import app.iduanju.ui.home.HomeFeedState
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvContinueCard
import app.iduanju.ui.tv.components.TvMenuOption
import app.iduanju.ui.tv.components.TvPosterCard
import app.iduanju.ui.tv.components.TvShelf
import app.iduanju.ui.tv.focus.LocalTvNavigate
import app.iduanju.ui.tv.focus.LocalTvPageMemory
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.TvMemory
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageKeys
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.source.TvSourceRepo
import app.iduanju.ui.tv.theme.TvDimens

private const val CONTINUE_LIMIT = 10
private const val RANKED_COUNT = 3

/**
 * 电视首页（原型 home.js）：片源 Tab、子榜 Chip、Hero 轮播、继续观看、榜单货架。
 * 页内状态（片源 / 子榜 / Hero 序号）由 [TvHomeState] 保留，返回时原样恢复。
 */
@Composable
fun TvHomeScreen(state: TvHomeState = viewModel(), feed: HomeFeedState = viewModel()) {
    val entries = rememberTvHomeEntries(feed)
    val context = state.resolve(feed, entries)
    val overlays = remember { TvHomeOverlays() }
    val registry = LocalTvRegistry.current
    HomeBoardLoaders(feed, context)
    val picks = context.tab?.boards?.firstOrNull()?.let { BoardCache.items[it.id]?.take(HERO_PICKS) }.orEmpty()
    TvPage(routeKey = TvRoutes.HOME, initialFocus = { HERO_KEY_DETAIL }) {
        TvPageKeys { event -> handleHeroKey(event, state, registry, picks.size) }
        HeroAutoplay(state, registry, picks.size, isPaused = overlays.channelsOpen)
        TvPageShell { HomeBody(context, state, picks, overlays) }
        HomeChannelsOverlay(overlays, context, state)
    }
}

/** 页面主体：顶栏、子榜、Hero、继续观看、货架；无片源时为空状态。 */
@Composable
private fun HomeBody(context: TvHomeContext, state: TvHomeState, picks: List<HGSeries>, overlays: TvHomeOverlays) {
    val navigate = LocalTvNavigate.current
    val page = context.page ?: return HomeEmptyState(onInstall = { navigate(TvRoutes.SOURCES) })
    val tab = context.tab ?: return
    HomeTopBar(context, state) { overlays.channelsOpen = true }
    HomeBoardRow(context, state, homeTabKey(page.key), hasHero = picks.isNotEmpty())
    if (page.isUnsupported) { HomeUnsupportedPage(page.label); return }
    if (picks.isNotEmpty()) {
        TvHomeHero(picks, state.heroIndex, tab.boards.first().title, homeBoardKey(tab.id), onOpen = { navigate(Routes.detail(it)) }, onPlay = { sid, ep -> navigate(Routes.player(sid, ep)) })
    }
    val scroll = shelfScroll()
    ContinueShelf(scroll)
    BoardShelves(scroll, page, tab)
}

/** 货架横向滚动状态按页面记忆，返回首页时保持位置。 */
@Composable
private fun shelfScroll(): ScrollState = TvMemory.stateOf(LocalTvPageMemory.current, "shelf-scroll") { ScrollState(0) }

/** 继续观看：只保留属于已启用片源的记录；没有记录时不显示。 */
@Composable
private fun ContinueShelf(scroll: ScrollState) {
    val library = app.iduanju.IdjApp.instance.library
    val navigate = LocalTvNavigate.current
    val records = library.continueWatching.filter { TvSourceRepo.isShowVisible(it.seriesId) }.take(CONTINUE_LIMIT)
    if (records.isEmpty()) return
    HomeShelfTitle("继续观看")
    TvShelf("继续观看", scroll, Modifier.padding(top = TvDimens.spaceSm), action = Triple("全部", "home:continue:all", { navigate(TvRoutes.HISTORY) })) {
        records.forEach { p -> TvContinueCard(p, key = "home:continue:${p.seriesId}", onClick = { navigate(Routes.resume(p)) }) }
    }
}

/** 榜单货架：首榜前三名（Hero 之后的名次）带排名徽标，「全部」进入通用网格页。 */
@Composable
private fun BoardShelves(scroll: ScrollState, page: TvHomePage, tab: TvHomeTab) {
    val navigate = LocalTvNavigate.current
    tab.boards.forEachIndexed { index, board ->
        val items = BoardCache.items[board.id] ?: return@forEachIndexed
        val ranked = index == 0
        val cards = items.drop(if (ranked) HERO_PICKS else 0)
        if (cards.isEmpty()) return@forEachIndexed
        HomeShelfTitle(board.title)
        TvShelf(board.title, scroll, Modifier.padding(top = TvDimens.spaceSm),
            action = Triple("全部", "home:shelf:${board.id}:all", { navigate(TvRoutes.collection("${page.label} · ${board.title}", items.map { it.seriesId })) })) {
            cards.forEachIndexed { i, s ->
                val rank = if (ranked && i < RANKED_COUNT) HERO_PICKS + i + 1 else 0
                TvPosterCard(s, key = "home:shelf:${board.id}:${s.seriesId}", onClick = { navigate(Routes.detail(s.seriesId)) }, rank = rank)
            }
        }
    }
}

/** 「频道」弹层：列出已启用片源，选中后跳到对应 Tab 并把焦点放在该 Tab 上。 */
@Composable
private fun HomeChannelsOverlay(overlays: TvHomeOverlays, context: TvHomeContext, state: TvHomeState) {
    val host = LocalTvOverlayHost.current
    LaunchedEffect(overlays.channelsOpen) {
        if (!overlays.channelsOpen) return@LaunchedEffect
        overlays.channelsOpen = false
        val options = context.entries.map { entry ->
            TvMenuOption(key = entry.token, label = entry.label, detail = "${entry.pages.size} 个片源", isSelected = entry.pages.any { it.key == context.page?.key }) {
                state.selectPage(entry.pages.first().key)
            }
        }
        host.menu(title = "频道", subtitle = "选择片源，直接跳到对应的 Tab", options = options)
    }
}
