package app.iduanju.ui.tv.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import app.iduanju.plugin.PluginStore
import app.iduanju.ui.home.BoardCache
import app.iduanju.ui.home.HomeFeedState
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.TvKey
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.TvChip
import app.iduanju.ui.tv.components.TvChipRow
import app.iduanju.ui.tv.components.TvEmptyState
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvTopTab
import app.iduanju.ui.tv.theme.TvDimens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

fun homeTabKey(pageKey: String) = "home:tab:$pageKey"
fun homeBoardKey(tabId: String) = "home:board:$tabId"
const val HOME_CHANNELS_KEY = "home:channels"
private const val TAB_ZONE = "home:tabs"
private const val BOARD_ZONE = "home:boards"

/** 首页内的弹层状态：频道列表是否打开。 */
class TvHomeOverlays {
    var channelsOpen by mutableStateOf(false)
}

/** 榜单首页数据：插件走 BoardCache（手机端共用），夹具片源拉榜单后种进同一个缓存。 */
@Composable
internal fun HomeBoardLoaders(feed: HomeFeedState, context: TvHomeContext) {
    val page = context.page ?: return
    LaunchedEffect(page.key) { (page.ref?.target as? PluginStore.Installed)?.let { feed.bootstrap(it, force = false) } }
    LaunchedEffect(page.key, context.tab?.id) { context.tab?.boards?.forEach { loadBoard(feed, page, it) } }
}

private suspend fun loadBoard(feed: HomeFeedState, page: TvHomePage, board: TvHomeBoard) {
    board.spec?.let { feed.loadBoard(it); return }
    val source = page.fixture ?: return
    val items = withContext(Dispatchers.IO) { runCatching { source.rank(board.id).items }.getOrDefault(emptyList()) }
    BoardCache.seed(board.id, items)
}

/** 顶栏：片源 Tab（下移固定落到选中的子榜）+ 右侧「频道」按钮。 */
@Composable
internal fun HomeTopBar(context: TvHomeContext, state: TvHomeState, onChannels: () -> Unit) {
    val currentTab = context.tab?.id.orEmpty()
    val nav = mapOf(TvKey.Direction.Down to homeBoardKey(currentTab))
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd), verticalAlignment = Alignment.Bottom) {
            context.entries.forEach { entry ->
                val key = entry.pages.first().key
                TvTopTab(homeTabKey(key), entry.label, isSelected = entry.pages.any { it.key == context.page?.key }, onClick = { state.selectPage(key) }, zone = TAB_ZONE, nav = nav)
            }
        }
        TvButton(HOME_CHANNELS_KEY, "频道", onChannels, zone = TAB_ZONE, nav = nav, icon = { TvIconView(TvIcon.Filter, tint = IdjThemeColors.secondary) })
    }
}

/** 子榜 Chip 行：上移固定回到选中的片源 Tab；有 Hero 时下移进入「查看详情」。 */
@Composable
internal fun HomeBoardRow(context: TvHomeContext, state: TvHomeState, selectedTabKey: String, hasHero: Boolean) {
    val page = context.page ?: return
    val nav = mapOf(TvKey.Direction.Up to selectedTabKey, TvKey.Direction.Down to if (hasHero) HERO_KEY_DETAIL else homeBoardKey(selectedTabKey))
    TvChipRow(Modifier.fillMaxWidth().padding(top = TvDimens.spaceXl)) {
        page.tabs.forEach { tab -> TvChip(homeBoardKey(tab.id), tab.label, { state.selectTab(tab.id) }, isSelected = tab.id == context.tab?.id, zone = BOARD_ZONE, nav = nav) }
    }
}

/** 首页没有可展示的片源时的空状态（原型 emptyPage）。 */
@Composable
fun HomeEmptyState(onInstall: () -> Unit) {
    Box(Modifier.fillMaxWidth().padding(top = TvDimens.spaceXxl)) {
        TvEmptyState(
            title = "暂未安装片源插件",
            message = "App 保持纯净，不内置任何片源。请前往片源管理导入插件包或添加订阅。",
            action = Triple("前往安装插件", "home:empty:install", onInstall),
        )
    }
}

/** 采集站 / 黄果等暂无电视货架的页面。 */
@Composable
fun HomeUnsupportedPage(label: String) {
    Box(Modifier.fillMaxWidth().padding(top = TvDimens.spaceXxl)) {
        TvEmptyState(title = "「$label」暂无电视端首页货架", message = "请到「找剧」或「搜索」浏览这个片源")
    }
}

/** 区块标题：原版 SectionHeader2 的 ✦ 装饰。 */
@Composable
fun HomeShelfTitle(title: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXs), modifier = Modifier.padding(bottom = TvDimens.spaceSm)) {
        Text("✦", color = IdjThemeColors.accent, fontSize = TvDimens.textMeta)
        Text(title, color = IdjThemeColors.text, fontSize = TvDimens.textTitle, fontWeight = FontWeight.ExtraBold)
    }
}
