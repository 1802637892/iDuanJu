package app.iduanju.ui.tv.discover

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.iduanju.IdjApp
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.focus.LocalTvNavigate
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.TvEmptyState
import app.iduanju.ui.tv.components.TvTopTab
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.source.TvSource
import app.iduanju.ui.tv.source.TvSourceRepo
import app.iduanju.ui.tv.theme.TvDimens

private const val HEADER_MARGIN_DP = 14

/**
 * 找剧 Tab（原型 discover.js）：顶部「榜单 / 筛选找片」文字 Tab，两种模式共用一个页面；
 * 返回时保留模式、片源、子榜、筛选条件与焦点。
 */
@Composable
fun TvDiscoverScreen(vm: TvDiscoverState = viewModel()) {
    val navigate = LocalTvNavigate.current
    val plugins = IdjApp.instance.plugins.plugins
    val sources = remember(plugins.size, plugins.map { it.enabled }.hashCode()) { TvSourceRepo.enabled() }
    val open: (String) -> Unit = { navigate(app.iduanju.ui.Routes.detail(it)) }
    TvPage(routeKey = TvRoutes.DISCOVER, initialFocus = { discoverTabKey(vm.mode) }) {
        DiscoverLoaders(vm, sources)
        TvPageShell {
            ModeTabs(vm)
            when (vm.mode) {
                TvDiscoverMode.Rank -> RankPanel(vm, sources, open)
                TvDiscoverMode.Filter -> FilterPanel(vm, sources, open)
            }
        }
    }
}

@Composable
private fun DiscoverLoaders(vm: TvDiscoverState, sources: List<TvSource>) {
    LaunchedEffect(sources, vm.mode, vm.sourceId, vm.boardId) {
        if (vm.mode == TvDiscoverMode.Rank) vm.resolve(sources)?.let { vm.loadRank(it) }
    }
    LaunchedEffect(sources, vm.mode, vm.filters["genre"]) {
        if (vm.mode == TvDiscoverMode.Filter) vm.resolve(sources)?.let { vm.loadPanel(it) }
    }
    LaunchedEffect(sources, vm.mode, vm.filters.toMap()) {
        if (vm.mode == TvDiscoverMode.Filter) vm.resolve(sources)?.let { vm.loadFiltered(it) }
    }
}

@Composable
private fun ModeTabs(vm: TvDiscoverState) {
    Row(Modifier.fillMaxWidth().padding(bottom = HEADER_MARGIN_DP.dp), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        TvDiscoverMode.entries.forEach { mode ->
            TvTopTab(key = discoverTabKey(mode), label = mode.label, isSelected = mode == vm.mode, onClick = { vm.mode = mode }, zone = "discover:tabs")
        }
    }
}

@Composable
private fun RankPanel(vm: TvDiscoverState, sources: List<TvSource>, open: (String) -> Unit) {
    val source = vm.resolve(sources)
    if (source == null) {
        TvEmptyState(title = "暂无已启用的片源", message = "到「我的 → 片源管理」启用片源后再来看榜单")
        return
    }
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceSm)) {
        DiscoverChipLine("片源", "discover:sources", discoverSourceKey(source.id),
            sources.map { s -> Triple(discoverSourceKey(s.id), s.name) { vm.sourceId = s.id; vm.boardId = null } })
        DiscoverChipLine("子榜", "discover:boards", vm.boardId?.let { discoverBoardKey(it) },
            source.boards.map { b -> Triple(discoverBoardKey(b.id), b.name) { vm.sourceId = source.id; vm.boardId = b.id } })
        RankStateText(vm)
        DiscoverRankList(vm.rankItems, open)
    }
}

@Composable
private fun RankStateText(vm: TvDiscoverState) {
    val text = when {
        vm.rankError != null -> vm.rankError
        vm.rankLoading -> "加载中…"
        else -> null
    } ?: return
    Text(text, color = if (vm.rankError != null) IdjThemeColors.danger else IdjThemeColors.secondary, fontSize = TvDimens.textMeta, modifier = Modifier.padding(top = TvDimens.spaceSm))
}

@Composable
private fun FilterPanel(vm: TvDiscoverState, sources: List<TvSource>, open: (String) -> Unit) {
    if (sources.isEmpty()) {
        TvEmptyState(title = "暂无已启用的片源", message = "到「我的 → 片源管理」启用片源后再来筛选")
        return
    }
    DiscoverFilterPanel(vm, onReset = { vm.filters.clear() }, onOpen = open)
}
