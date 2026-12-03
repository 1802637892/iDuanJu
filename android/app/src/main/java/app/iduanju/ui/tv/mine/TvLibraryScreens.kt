package app.iduanju.ui.tv.mine

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.iduanju.IdjApp
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.data.Catalog
import app.iduanju.data.WatchProgress
import app.iduanju.ui.Routes
import app.iduanju.ui.home.HomeFmt
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconButton
import app.iduanju.ui.tv.components.TvMenuOption
import app.iduanju.ui.tv.components.TvPosterCard
import app.iduanju.ui.tv.components.TvProgressBar
import app.iduanju.ui.tv.focus.LocalTvNavigate
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.LocalTvToast
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.formatAgo
import app.iduanju.ui.tv.formatSeconds
import app.iduanju.ui.tv.source.TvSourceRepo
import app.iduanju.ui.tv.theme.TvDimens
import coil.compose.AsyncImage

private const val GRID_COLUMNS = 8
private const val THUMB_WIDTH_DP = 40

/** 二级页标题区：左侧标题与说明，右侧操作按钮（返回由遥控器返回键负责）。 */
@Composable
private fun PageHeader(title: String, subtitle: String?, actions: (@Composable () -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().padding(bottom = TvDimens.spaceLg), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
            Text(title, color = IdjThemeColors.text, fontSize = TvDimens.textHero, fontWeight = FontWeight.ExtraBold)
            subtitle?.let { Text(it, color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta) }
        }
        actions?.invoke()
    }
}

/** 资料库空状态：带一个可聚焦按钮，保证页面上始终有焦点。 */
@Composable
private fun LibraryEmpty(key: String, title: String, message: String) {
    val navigate = LocalTvNavigate.current
    app.iduanju.ui.tv.components.TvEmptyState(title = title, message = message, action = Triple("去首页看看", key) {
        app.iduanju.ui.tv.TvMemoryHolder.lastTab = TvRoutes.HOME
        navigate(TvRoutes.HOME)
    })
}

/** 观看历史（原型 history 页）：确认键续播，右侧 ✕ 删除；删除 / 清空后焦点落到相邻项。 */
@Composable
fun TvHistoryScreen() {
    val navigate = LocalTvNavigate.current
    val host = LocalTvOverlayHost.current
    val toast = LocalTvToast.current
    val registry = LocalTvRegistry.current
    val lib = IdjApp.instance.library
    val records = remember(lib.history.size) { lib.continueWatching.filter { TvSourceRepo.isShowVisible(it.seriesId) } }
    TvPage(routeKey = TvRoutes.HISTORY, initialFocus = { records.firstOrNull()?.let { "history:row:${it.seriesId}" } ?: "history:empty:home" }) {
        TvPageShell {
            if (records.isEmpty()) { LibraryEmpty("history:empty:home", "还没有观看记录", "看过的剧会按最近观看排在这里，可从上次的位置继续"); return@TvPageShell }
            PageHeader("观看历史", "共 ${records.size} 部 · OK 键续播，右侧 ✕ 删除", actions = { ClearHistoryButton(records.size, host, toast, registry) })
            HistoryList(records, onResume = { navigate(Routes.resume(it)) }, onRemove = { p, neighbor ->
                lib.removeProgress(p.seriesId); toast.show("已删除观看记录"); registry.requestFocus(neighbor); Unit
            })
        }
    }
}

@Composable
private fun ClearHistoryButton(count: Int, host: app.iduanju.ui.tv.components.TvOverlayHost, toast: app.iduanju.ui.tv.focus.TvToast, registry: app.iduanju.ui.tv.focus.TvFocusRegistry) {
    val onConfirm: () -> Unit = { app.iduanju.IdjApp.instance.library.clearHistory(); toast.show("已清空观看记录"); registry.requestFocus("history:empty:home"); Unit }
    TvButton("history:clear", "清空", { host.confirm("清空全部观看记录？", "只删除本机的观看进度，收藏不受影响。", "清空 $count 条记录", onConfirm) },
        icon = { app.iduanju.ui.tv.components.TvIconView(TvIcon.Delete, tint = IdjThemeColors.secondary) })
}

/** 历史列表：每行右侧单独的 ✕；删除后焦点落到相邻的那一行（原型 neighborOf）。 */
@Composable
private fun HistoryList(records: List<WatchProgress>, onResume: (WatchProgress) -> Unit, onRemove: (WatchProgress, String) -> Unit) {
    val ids = records.map { it.seriesId }
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
        records.forEach { p ->
            val neighbor = neighborKey(ids, p.seriesId)?.let { "history:row:$it" } ?: "history:empty:home"
            HistoryItem(p, onResume = { onResume(p) }, onRemove = { onRemove(p, neighbor) })
        }
    }
}

/** 删除某项后应聚焦的相邻项：优先后一项，没有则前一项（原型 neighborOf）。 */
internal fun neighborKey(ids: List<String>, removedId: String): String? {
    val index = ids.indexOf(removedId)
    return ids.getOrNull(index + 1) ?: ids.getOrNull(index - 1)
}

/** 原版 HistoryRow：小海报、标题、「看到第N集 · m:ss」、进度条，右侧单独的 ✕。 */
@Composable
private fun HistoryItem(p: WatchProgress, onResume: () -> Unit, onRemove: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        val focus = tvFocus(key = "history:row:${p.seriesId}", onClick = onResume, shape = RoundedCornerShape(TvDimens.cardRadius), zone = "history:list")
        val c = IdjThemeColors
        val bg = if (focus.focused) c.text else Color.Transparent
        val tint = if (focus.focused) c.bg else c.text
        val sub = if (focus.focused) c.elevated else c.secondary
        Row(focus.modifier.weight(1f).background(bg, RoundedCornerShape(TvDimens.cardRadius)).padding(horizontal = TvDimens.spaceMd, vertical = TvDimens.spaceSm), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
            Thumb(p.cover.ifEmpty { Catalog.peekCover(p.seriesId) }, p.title, THUMB_WIDTH_DP)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(p.title, color = tint, fontSize = TvDimens.textBody, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("看到第${p.episodeNumber}集 · ${formatSeconds(p.seconds)}", color = sub, fontSize = TvDimens.textSmall)
                TvProgressBar(p.fraction, Modifier.width(160.dp))
            }
            Text(formatAgo(p.updatedAt), color = sub, fontSize = TvDimens.textSmall)
        }
        TvIconButton(key = "history:remove:${p.seriesId}", icon = TvIcon.Close, onClick = onRemove, zone = "history:list")
    }
}

@Composable
private fun Thumb(cover: String, title: String, widthDp: Int) {
    val shape = RoundedCornerShape(TvDimens.cellRadius)
    Box(Modifier.width(widthDp.dp).aspectRatio(3f / 4f).clip(shape).background(IdjThemeColors.elevated), contentAlignment = Alignment.Center) {
        if (cover.isNotBlank()) AsyncImage(cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Text(title.take(1), color = IdjThemeColors.secondary, fontSize = TvDimens.textBody)
    }
}

/** 我的收藏（原型 favorites 页）：按收藏时间排列，OK 打开操作菜单（立即播放 / 查看详情 / 移出收藏）。 */
@Composable
fun TvFavoritesScreen() {
    val navigate = LocalTvNavigate.current
    val host = LocalTvOverlayHost.current
    val registry = LocalTvRegistry.current
    val lib = IdjApp.instance.library
    val shows = remember(lib.favorites.size) { lib.favorites.entries.sortedByDescending { it.value.third }.filter { TvSourceRepo.isShowVisible(it.key) } }
    TvPage(routeKey = TvRoutes.FAVORITES) {
        TvPageShell {
            PageHeader("我的收藏 · ${shows.size}", if (shows.isEmpty()) null else "按收藏时间排列 · OK 键打开操作菜单")
            if (shows.isEmpty()) { LibraryEmpty("favorites:empty:home", "还没有收藏", "在详情页或播放页按 ♥ 收藏喜欢的剧"); return@TvPageShell }
            PosterCards(shows.map { (sid, v) -> HGSeries(seriesId = sid, title = v.first, cover = v.second) }, "favorites") { sid ->
                host.menu(shows.first { it.key == sid }.value.first, "收藏操作", listOf(
                    TvMenuOption("play", "立即播放", detail = lib.progress(sid)?.let { "续播第 ${it.episodeNumber} 集" } ?: "从第 1 集开始") { navigate(Routes.player(sid, lib.progress(sid)?.episodeNumber ?: 1)) },
                    TvMenuOption("detail", "查看详情") { navigate(Routes.detail(sid)) },
                    TvMenuOption("remove", "移出收藏") { removeFavorite(sid, neighborKey(shows.map { it.key }, sid)?.let { "favorites:$it" } ?: "favorites:empty:home", registry) },
                ))
            }
        }
    }
}

/** 移出收藏后把焦点落到相邻的那张卡（没有则落到空状态按钮）。 */
private fun removeFavorite(sid: String, fallback: String, registry: app.iduanju.ui.tv.focus.TvFocusRegistry) {
    IdjApp.instance.library.removeFavorite(sid)
    registry.requestFocus(fallback)
}

/** 首页货架「全部」的通用网格页（原型 collection 页）。 */
@Composable
fun TvCollectionScreen(title: String, ids: List<String>) {
    val navigate = LocalTvNavigate.current
    val shows = ids.mapNotNull { id -> IdjApp.instance.library.history.firstOrNull { it.seriesId == id }?.let { HGSeries(seriesId = id, title = it.title, cover = it.cover) } ?: HGSeries(seriesId = id, title = Catalog.peekTitle(id), cover = Catalog.peekCover(id)) }
    TvPage(routeKey = "collection/$title") {
        TvPageShell {
            PageHeader(title, "共 ${shows.size} 部")
            if (shows.isEmpty()) { LibraryEmpty("collection:empty:home", "暂时没有内容", "对应片源可能已停用，可在「我的 › 片源管理」中重新开启"); return@TvPageShell }
            PosterCards(shows, "collection") { navigate(Routes.detail(it)) }
        }
    }
}

/** 海报网格：每行 [GRID_COLUMNS] 张，按前缀生成焦点 key。 */
@Composable
private fun PosterCards(shows: List<HGSeries>, prefix: String, onOpen: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
        shows.chunked(GRID_COLUMNS).forEach { rowItems ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
                rowItems.forEach { s -> TvPosterCard(s, key = "$prefix:${s.seriesId}", onClick = { onOpen(s.seriesId) }, meta = HomeFmt.meta(s), zone = "$prefix:grid") }
            }
        }
    }
}
