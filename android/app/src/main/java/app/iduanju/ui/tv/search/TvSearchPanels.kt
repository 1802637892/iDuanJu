package app.iduanju.ui.tv.search

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.ui.home.HomeFmt
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.components.TvChip
import app.iduanju.ui.tv.components.TvChipRow
import app.iduanju.ui.tv.components.TvEmptyState
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvPosterCard
import app.iduanju.ui.tv.components.TvRankBadge
import app.iduanju.ui.tv.components.TvSectionTitle
import app.iduanju.ui.tv.discover.heatLabel
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.theme.TvDimens
import coil.compose.AsyncImage
import java.util.Random

const val ALL_SOURCES_LABEL = "全站并发"
private const val TOP_RANK_COUNT = 3
private const val DISCOVER_LIMIT = 8
private const val DISCOVER_SKIP = 3
private const val RESULT_COLUMNS = 8
private const val SEED_SALT = 1L
private const val MEDAL_ALPHA = 0.55f

fun searchSourceKey(id: String?) = "search:source:${id ?: "all"}"

/** 原版 v1.0.8 秒选片源条：「全站并发」+ 各已启用片源，单选；选中项预置为分区记忆。 */
@Composable
fun SearchSourceStrip(vm: TvSearchState, sources: List<app.iduanju.ui.tv.source.TvSource>) {
    if (sources.size < 2) return
    Row(Modifier.fillMaxWidth().padding(bottom = TvDimens.spaceMd), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Text("秒选片源", color = IdjThemeColors.text.copy(alpha = 0.64f), fontSize = TvDimens.textMeta)
        TvChipRow(Modifier.weight(1f)) {
            TvChip(searchSourceKey(null), ALL_SOURCES_LABEL, { vm.selectSource(null) }, isSelected = vm.sourceId == null, zone = "search:sources")
            sources.forEach { s -> TvChip(searchSourceKey(s.id), s.name, { vm.selectSource(s.id) }, isSelected = vm.sourceId == s.id, zone = "search:sources") }
        }
    }
}

/** 落地页（查询串为空）：历史搜索、搜索发现、搜索实时排行。 */
@Composable
fun SearchLanding(vm: TvSearchState, onPick: (String) -> Unit, onOpen: (String) -> Unit, onClearHistory: () -> Unit) {
    val history = app.iduanju.IdjApp.instance.library.searchHistory
    val discover = rememberDiscover(vm.hot)
    if (history.isNotEmpty()) TvSectionTitle("历史搜索", Modifier.padding(top = TvDimens.spaceSm))
    if (history.isNotEmpty()) TvChipRow(Modifier.fillMaxWidth()) {
        history.forEach { term -> TvChip("search:history:$term", term, { onPick(term) }, zone = "search:history") }
        TvChip("search:history:clear", "全部删除", onClearHistory, zone = "search:history", modifier = Modifier.padding(start = TvDimens.spaceLg))
    }
    if (discover.isNotEmpty()) TvSectionTitle("搜索发现", Modifier.padding(top = TvDimens.spaceXl))
    if (discover.isNotEmpty()) TvChipRow(Modifier.fillMaxWidth()) {
        discover.forEachIndexed { index, item -> TvChip("search:discovery:$index", item.first + (item.second?.let { " ·$it" } ?: ""), { onPick(item.first) }, zone = "search:discovery") }
    }
    Ranking(vm.hot, onOpen)
}

/** 搜索发现：热搜榜第 4 名起的剧名，按固定种子打乱（与手机端 SearchLandingContent 一致），每 3 个标一个「热」。 */
@Composable
private fun rememberDiscover(hot: List<HGSeries>): List<Pair<String, String?>> {
    val titles = if (hot.size > DISCOVER_SKIP) hot.drop(DISCOVER_SKIP).map { it.title }.shuffled(Random(System.identityHashCode(hot) + SEED_SALT)).take(DISCOVER_LIMIT) else emptyList()
    return titles.mapIndexed { index, title -> title to if (index % DISCOVER_SKIP == 0) "热" else null }
}

@Composable
private fun Ranking(hot: List<HGSeries>, onOpen: (String) -> Unit) {
    if (hot.isEmpty()) return
    TvSectionTitle("搜索实时排行", Modifier.padding(top = TvDimens.spaceXl))
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
        hot.take(TOP_RANK_COUNT).forEachIndexed { index, s -> TopRankCard(s, index + 1, onOpen, Modifier.weight(1f)) }
    }
    Column(Modifier.padding(top = TvDimens.spaceMd), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
        hot.drop(TOP_RANK_COUNT).chunked(2).forEach { pair ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
                pair.forEach { s -> CompactRankRow(s, hot.indexOf(s) + 1, onOpen, Modifier.weight(1f)) }
            }
        }
    }
}

/** 原版 TopRankCard：海报 + 底部奖牌色渐变 + TOPn / 剧名 / 集数与热度。 */
@Composable
private fun TopRankCard(show: HGSeries, rank: Int, onOpen: (String) -> Unit, modifier: Modifier) {
    val focus = tvFocus(key = "search:rank:${show.seriesId}", onClick = { onOpen(show.seriesId) }, shape = RoundedCornerShape(TvDimens.posterRadius), zone = "search:top")
    val c = IdjThemeColors
    val medal = medalColor(rank)
    Box(
        focus.modifier.then(modifier).aspectRatio(3f / 4f).clip(RoundedCornerShape(TvDimens.posterRadius)).background(c.elevated)
            .then(if (focus.focused) Modifier.border(TvDimens.focusRing, c.accent, RoundedCornerShape(TvDimens.posterRadius)) else Modifier),
    ) {
        if (show.cover.isNotBlank()) AsyncImage(show.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Transparent, medal.copy(alpha = MEDAL_ALPHA)), startY = 400f)))
        Column(Modifier.align(Alignment.BottomStart).padding(TvDimens.spaceMd), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("TOP$rank", color = medal, fontSize = TvDimens.textSmall, fontWeight = FontWeight.ExtraBold)
            Text(show.title, color = c.text, fontSize = TvDimens.textTitle, fontWeight = FontWeight.Bold, maxLines = 1)
            Text("${show.episodeCount} 集 · ${heatLabel(show)}", color = c.text.copy(alpha = 0.8f), fontSize = TvDimens.textSmall)
        }
    }
}

/** 原版 CompactRankRow：小海报右上角名次 + 剧名 + 热度 / 集数。 */
@Composable
private fun CompactRankRow(show: HGSeries, rank: Int, onOpen: (String) -> Unit, modifier: Modifier) {
    val focus = tvFocus(key = "search:rank:${show.seriesId}", onClick = { onOpen(show.seriesId) }, shape = RoundedCornerShape(TvDimens.cardRadius))
    val c = IdjThemeColors
    val bg = if (focus.focused) c.text else Color.Transparent
    val tint = if (focus.focused) c.bg else c.text
    Row(focus.modifier.then(modifier).background(bg, RoundedCornerShape(TvDimens.cardRadius)).padding(TvDimens.spaceSm), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Box(Modifier.width(36.dp).aspectRatio(3f / 4f).clip(RoundedCornerShape(TvDimens.cellRadius)).background(c.elevated)) {
            if (show.cover.isNotBlank()) AsyncImage(show.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            TvRankBadge(rank, Modifier.align(Alignment.TopEnd).padding(2.dp).size(16.dp))
        }
        Column {
            Text(show.title, color = tint, fontSize = TvDimens.textBody, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Text("${heatLabel(show)} · ${show.episodeCount}集", color = if (focus.focused) c.elevated else c.secondary, fontSize = TvDimens.textSmall)
        }
    }
}

@Composable
private fun medalColor(rank: Int): Color = when (rank) { 1 -> IdjThemeColors.gold; 2 -> IdjThemeColors.silver; else -> IdjThemeColors.bronze }

/** 结果页：标题「搜索「q」」+ 当前片源 + 海报网格；无结果时显示空状态。 */
@Composable
fun SearchResults(vm: TvSearchState, sources: List<app.iduanju.ui.tv.source.TvSource>, onOpen: (String) -> Unit) {
    val sourceLabel = vm.activeSource(sources)?.name ?: ALL_SOURCES_LABEL
    TvSectionTitle("搜索「${vm.query}」", Modifier.padding(top = TvDimens.spaceSm), trailing = { Text("当前片源：$sourceLabel", color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta) })
    val items = vm.items
    if (vm.loading && items.isEmpty()) { Text("搜索中…", color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta); return }
    if (vm.error != null && items.isEmpty()) { TvEmptyState(title = "搜索失败", message = vm.error); return }
    if (items.isEmpty()) { TvEmptyState(title = "无搜索结果", message = "换个关键词，或切换到其他片源试试"); return }
    Column(Modifier.padding(top = TvDimens.spaceMd), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
        items.chunked(RESULT_COLUMNS).forEach { rowItems ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
                rowItems.forEach { s -> TvPosterCard(s, key = "search:result:${s.seriesId}", onClick = { onOpen(s.seriesId) }, meta = HomeFmt.meta(s), zone = "search:results") }
            }
        }
    }
}
