package app.iduanju.ui.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.focus.LocalTvCatchAll
import app.iduanju.ui.tv.focus.LocalTvFocusScope
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.RAIL_CATCH_ALL
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.theme.TvDimens

private val RAIL_ZONE = "rail"
private const val RAIL_FOCUS_WAIT_MS = 1_000L

private data class RailTab(val route: String, val label: String, val icon: TvIcon)

private val RailTabs = listOf(
    RailTab(TvRoutes.SEARCH, "搜索", TvIcon.Search),
    RailTab(TvRoutes.HOME, "首页", TvIcon.Home),
    RailTab(TvRoutes.DISCOVER, "找剧", TvIcon.Grid),
    RailTab(TvRoutes.MINE, "我的", TvIcon.Person),
)

/**
 * 左侧导航栏（原型 js/ui/rail.js）：搜索 / 首页 / 找剧 / 我的。
 * 只能从左边进入，进入时落在当前 Tab；内部上下移动不越界；按右键回到内容区上次停留的位置。
 */
@Composable
fun TvRail(currentTab: String, onSelect: (String) -> Unit) {
    val registry = LocalTvRegistry.current
    val pageScope = registry.pageScope ?: return
    val latestOnSelect by rememberUpdatedState(onSelect)
    // 当前 Tab 即侧栏的记忆位置：从内容区左移进入时落在当前 Tab（须在页面挂好各自的分区记忆之后写入）
    SideEffect { registry.zoneMemory[RAIL_ZONE] = railKey(currentTab) }
    RailPendingFocus(registry, railKey(currentTab))
    CompositionLocalProvider(LocalTvFocusScope provides pageScope, LocalTvCatchAll provides RAIL_CATCH_ALL) {
        Column(
            Modifier.fillMaxHeight().padding(start = TvDimens.railLeft, top = TvDimens.safeY, bottom = TvDimens.safeY),
            verticalArrangement = Arrangement.Center,
        ) {
            RailBody(currentTab, latestOnSelect)
        }
    }
}

/** 切回首页后焦点停在侧栏目标 Tab：等节点附加后聚焦一次。 */
@Composable
private fun RailPendingFocus(registry: app.iduanju.ui.tv.focus.TvFocusRegistry, key: String) {
    LaunchedEffect(key, registry.pendingRailFocus) {
        val pending = registry.pendingRailFocus ?: return@LaunchedEffect
        if (pending != key) return@LaunchedEffect
        val node = withTimeoutOrNull(RAIL_FOCUS_WAIT_MS) {
            androidx.compose.runtime.snapshotFlow { registry.nodesVersion; registry.find(pending)?.takeIf { it.isAttached } }.filterNotNull().first()
        }
        if (node != null && registry.requestFocus(pending)) registry.pendingRailFocus = null
    }
}

@Composable
private fun RailBody(currentTab: String, onSelect: (String) -> Unit) {
    val c = IdjThemeColors
    val shape = RoundedCornerShape(50)
    Column(
        Modifier.width(TvDimens.railWidth).background(Color(0xE60E0E12), shape).border(1.dp, Color.White.copy(alpha = 0.1f), shape)
            .padding(vertical = TvDimens.spaceLg),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(TvDimens.spaceLg),
    ) {
        Box(Modifier.size(26.dp).background(Brush.horizontalGradient(listOf(c.accent, Color(0xFFA8DF28))), CircleShape), contentAlignment = Alignment.Center) {
            Text("i", color = c.onAccent, fontSize = TvDimens.textTitle, fontWeight = FontWeight.ExtraBold, fontStyle = FontStyle.Italic)
        }
        Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
            RailTabs.forEach { tab -> RailItem(tab, isCurrent = tab.route == currentTab, onSelect = onSelect) }
        }
    }
}

@Composable
private fun RailItem(tab: RailTab, isCurrent: Boolean, onSelect: (String) -> Unit) {
    val key = railKey(tab.route)
    val focus = tvFocus(key = key, onClick = { onSelect(tab.route) }, shape = RoundedCornerShape(TvDimens.cardRadius), zone = RAIL_ZONE)
    Column(
        focus.modifier.width(TvDimens.railItemWidth).padding(vertical = TvDimens.spaceSm).background(railBackground(focus.focused, isCurrent), RoundedCornerShape(TvDimens.cardRadius)),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        TvIconView(tab.icon, tint = railTint(focus.focused, isCurrent), size = 18.dp)
        Spacer(Modifier.height(2.dp))
        Text(tab.label, color = railTint(focus.focused, isCurrent), fontSize = TvDimens.textSmall, fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Normal)
    }
}

@Composable
private fun railBackground(isFocused: Boolean, isCurrent: Boolean): Color = when {
    isFocused -> IdjThemeColors.text
    isCurrent -> Color.White.copy(alpha = 0.11f)
    else -> Color.Transparent
}

@Composable
private fun railTint(isFocused: Boolean, isCurrent: Boolean): Color = when {
    isFocused -> IdjThemeColors.bg
    isCurrent -> IdjThemeColors.accent
    else -> IdjThemeColors.text.copy(alpha = 0.62f)
}

/** 侧栏项的焦点 key：rail:<route 去 tv- 前缀>，与原型一致。 */
fun railKey(route: String): String = "rail:" + route.removePrefix("tv-")

/** 按键提示（原型 .key-hint），只展示不聚焦，仅在一级页显示。 */
@Composable
fun TvKeyHint() {
    val c = IdjThemeColors
    Column(
        Modifier.padding(start = TvDimens.railLeft, bottom = TvDimens.spaceMd).width(TvDimens.railWidth),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        listOf("方向键 移动", "OK 确认", "返回 逐级返回").forEach {
            Text(it, color = c.text.copy(alpha = 0.64f), fontSize = TvDimens.textSmall, maxLines = 1)
        }
    }
}
