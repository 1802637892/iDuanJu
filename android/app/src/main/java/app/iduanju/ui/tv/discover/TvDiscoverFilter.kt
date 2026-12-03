package app.iduanju.ui.tv.discover

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import app.iduanju.core.hongguo.HGFilterRow
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.TvKey
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.TvChip
import app.iduanju.ui.tv.components.TvChipRow
import app.iduanju.ui.tv.components.TvEmptyState
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvPosterCard
import app.iduanju.ui.tv.theme.TvDimens

private const val GRID_COLUMNS = 8
private val LABEL_WIDTH = 40.dp
private val CardBorder = Color.White.copy(alpha = 0.11f)

/** 筛选找片模式：维度行、「已选 · 共 N 部」汇总与结果网格（原型 filterPanel）。 */
@Composable
fun DiscoverFilterPanel(state: TvDiscoverState, onReset: () -> Unit, onOpen: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceSm)) {
        FilterCard(state, onReset)
        FilterGrid(state.filterItems, state.filterError, onOpen)
    }
}

@Composable
private fun FilterCard(state: TvDiscoverState, onReset: () -> Unit) {
    val rows = state.rows()
    Column(
        Modifier.fillMaxWidth().background(Color.White.copy(alpha = 0.055f), RoundedCornerShape(TvDimens.cardRadius))
            .border(1.dp, CardBorder, RoundedCornerShape(TvDimens.cardRadius))
            .padding(horizontal = TvDimens.spaceXl, vertical = TvDimens.spaceLg),
        verticalArrangement = Arrangement.spacedBy(TvDimens.spaceSm),
    ) {
        rows.forEachIndexed { index, row -> DimensionLine(row, state, isLast = index == rows.lastIndex) }
        if (rows.isEmpty()) PanelStateText(state.panelError)
        SummaryRow(state, onReset)
    }
}

@Composable
private fun PanelStateText(error: String?) {
    val text = error ?: "这个片源不支持筛选"
    Text(text, color = if (error != null) IdjThemeColors.danger else IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
}

/** 一个维度一行「全部 + 选项」；最后一个维度下移固定落到「重置」，否则会越过汇总行直接进网格。 */
@Composable
private fun DimensionLine(row: HGFilterRow, state: TvDiscoverState, isLast: Boolean) {
    val zone = "discover:dim:${row.type}"
    val selected = state.filters[row.type]
    val nav = if (isLast) mapOf(TvKey.Direction.Down to DISCOVER_FILTER_RESET_KEY) else emptyMap()
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Text(row.name, color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta, modifier = Modifier.width(LABEL_WIDTH))
        TvChipRow(Modifier.weight(1f)) {
            TvChip(discoverFilterKey(row.type, DISCOVER_ALL_OPTION), "全部", { state.selectFilter(row.type, DISCOVER_ALL_OPTION) }, isSelected = selected == null, zone = zone, nav = nav)
            row.items.forEach { option ->
                TvChip(discoverFilterKey(row.type, option.id), option.name, { state.selectFilter(row.type, option.id) }, isSelected = selected == option.id, zone = zone, nav = nav)
            }
        }
    }
}

/** 「已选：… · 共 N 部」+ 重置（原型 summaryLine）。 */
@Composable
private fun SummaryRow(state: TvDiscoverState, onReset: () -> Unit) {
    val c = IdjThemeColors
    val picks = state.rows().mapNotNull { row ->
        state.filters[row.type]?.let { value -> row.items.firstOrNull { it.id == value }?.name ?: value }
    }
    val summary = if (picks.isEmpty()) "全部剧集" else picks.joinToString(" · ")
    Row(Modifier.fillMaxWidth().padding(top = TvDimens.spaceMd), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("已选：", color = c.secondary, fontSize = TvDimens.textMeta)
            Text(summary, color = c.accent, fontSize = TvDimens.textMeta)
            Text(" · 共 ${state.filterItems.size} 部", color = c.secondary, fontSize = TvDimens.textMeta)
        }
        TvButton(key = DISCOVER_FILTER_RESET_KEY, text = "重置", onClick = onReset, icon = { TvIconView(TvIcon.Refresh, tint = c.secondary) })
    }
}

@Composable
private fun FilterGrid(items: List<HGSeries>, error: String?, onOpen: (String) -> Unit) {
    if (items.isEmpty()) {
        val title = if (error != null) "加载失败" else "没有符合条件的剧集"
        val message = error ?: "放宽一个条件，或按「重置」重新挑选"
        TvEmptyState(title = title, message = message)
        return
    }
    Column(Modifier.padding(top = TvDimens.spaceLg), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
        items.chunked(GRID_COLUMNS).forEach { rowItems ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
                rowItems.forEach { s -> TvPosterCard(s, key = "discover:grid:${s.seriesId}", onClick = { onOpen(s.seriesId) }, zone = "discover:grid") }
            }
        }
    }
}
