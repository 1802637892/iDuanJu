package app.iduanju.ui.tv.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.iduanju.IdjApp
import app.iduanju.core.hongguo.HGSeriesDetail
import app.iduanju.data.Catalog
import app.iduanju.ui.Routes
import app.iduanju.ui.player.PlayerFixture
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.focus.LocalTvNavigate
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconButton
import app.iduanju.ui.tv.components.TvOverlayVariant
import app.iduanju.ui.tv.components.TvProgressBar
import app.iduanju.ui.tv.components.TvSectionTitle
import app.iduanju.ui.tv.components.TvTagRow
import app.iduanju.ui.tv.focus.LocalTvToast
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.TvMemory
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.theme.TvDimens
import app.iduanju.ui.tv.tvResumeTarget
import coil.compose.AsyncImage
import kotlinx.coroutines.ensureActive

private const val PLAY_KEY = "detail:play"
private const val FAVORITE_KEY = "detail:favorite"
private const val INTRO_KEY = "detail:intro"
private const val ACTIONS_ZONE = "detail:actions"
private val DetailActionShape = RoundedCornerShape(50)
private val PosterShape = RoundedCornerShape(TvDimens.posterRadius)
private val ActionSize = 40.dp

/**
 * 详情页（原型 detail.js）：左海报右信息，主按钮三态 + 收藏 + 简介，下方直接是选集区。
 * 初始焦点在主按钮；下移进入选集区；简介用弹层显示全文。
 */
@Composable
fun TvDetailScreen(seriesId: String) {
    val navigate = LocalTvNavigate.current
    val open: (String) -> Unit = { navigate(Routes.detail(it)) }
    TvPage(routeKey = "${TvRoutes.DETAIL}/$seriesId", initialFocus = { PLAY_KEY }) { memory ->
        var detail by remember(seriesId) { mutableStateOf<HGSeriesDetail?>(null) }
        var error by remember(seriesId) { mutableStateOf<String?>(null) }
        LaunchedEffect(seriesId) { error = loadDetail(seriesId) { detail = it } }
        val d = detail
        TvPageShell {
            if (d == null) {
                DetailLoading(error)
            } else {
                DetailHero(d, memory) { ep -> navigate(Routes.player(seriesId, ep)) }
                DetailEpisodes(d, memory, open) { ep -> navigate(Routes.player(seriesId, ep)) }
            }
        }
    }
}

private suspend fun loadDetail(seriesId: String, set: (HGSeriesDetail) -> Unit): String? = try {
    val d = if (PlayerFixture.isFixture(seriesId)) {
        PlayerFixture.detailProvider?.invoke(seriesId) ?: Catalog.load(seriesId)
    } else Catalog.load(seriesId)
    kotlinx.coroutines.currentCoroutineContext().ensureActive()
    set(d)
    null
} catch (e: kotlinx.coroutines.CancellationException) {
    throw e
} catch (e: Exception) {
    e.message ?: "加载失败"
}

@Composable
private fun DetailLoading(error: String?) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (error == null) Text("加载中…", color = IdjThemeColors.secondary, fontSize = TvDimens.textBody)
        else app.iduanju.ui.tv.components.TvEmptyState(title = "加载失败", message = error)
    }
}

@Composable
private fun DetailHero(d: HGSeriesDetail, memory: app.iduanju.ui.tv.focus.TvPageMemory, onPlay: (Int) -> Unit) {
    val progress = IdjApp.instance.library.progress(d.seriesId)
    val c0 = IdjThemeColors
    Row(Modifier.padding(top = TvDimens.spaceXxl).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXxl)) {
        DetailPoster(d)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceSm)) {
            Text(d.source.ifEmpty { "本地样例" }, color = IdjThemeColors.text, fontSize = TvDimens.textSmall,
                modifier = Modifier.background(Color.Black.copy(alpha = 0.32f), RoundedCornerShape(TvDimens.tagRadius))
                    .border(1.dp, c0.glassBorder, RoundedCornerShape(TvDimens.tagRadius))
                    .padding(horizontal = 7.dp, vertical = 2.dp))
            Text(d.title, color = IdjThemeColors.text, fontSize = TvDimens.textDisplay, fontWeight = FontWeight.ExtraBold)
            DetailMeta(d)
            DetailActions(d, progress, onPlay)
            TvTagRow(d.tags)
            if (d.actors.isNotEmpty()) Text("主演：${castLabel(d)}", color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
            Text(d.desc, color = IdjThemeColors.secondary, fontSize = TvDimens.textBody, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 512.dp))
        }
    }
}

/** 主演文案：优先 cast 列表，否则用演员名字列表。 */
private fun castLabel(d: HGSeriesDetail): String =
    d.cast.takeIf { it.isNotEmpty() }?.joinToString(" / ") { it.name } ?: d.actors.joinToString(" / ")

@Composable
private fun DetailPoster(d: HGSeriesDetail) {
    Box(Modifier.width(POSTER_WIDTH_DP.dp).aspectRatio(3f / 4f).clip(PosterShape).background(IdjThemeColors.elevated)) {
        if (d.cover.isNotBlank()) AsyncImage(d.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Text(d.title.take(2), color = IdjThemeColors.secondary, fontSize = TvDimens.textHero, fontWeight = FontWeight.Bold, modifier = Modifier.align(Alignment.Center))
    }
}

private const val POSTER_WIDTH_DP = 176

@Composable
private fun DetailMeta(d: HGSeriesDetail) {
    val parts = listOfNotNull("全${d.totalEps}集", d.author.takeIf { it.isNotBlank() }, d.hotText.takeIf { it.isNotBlank() })
    Text(parts.joinToString(" · "), color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
    val favorites = if (d.favoriteCount > 0) "${app.iduanju.ui.home.HomeFmt.count(d.favoriteCount)}收藏" else null
    val stats = listOfNotNull(d.episodeLabel.takeIf { it.isNotBlank() }, favorites)
    if (stats.isNotEmpty()) Text(stats.joinToString(" · "), color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
}

/** 主按钮三态 + 收藏 + 简介；按钮行是一个分区，从选集区上移时回到上次停留的按钮。 */
@Composable
private fun DetailActions(d: HGSeriesDetail, progress: app.iduanju.data.WatchProgress?, onPlay: (Int) -> Unit) {
    val resume = tvResumeTarget(d.seriesId, d.totalEps, progress)
    val lib = IdjApp.instance.library
    val toast = LocalTvToast.current
    val overlays = LocalTvOverlayHost.current
    val registry = LocalTvRegistry.current
    var favoriteTick by remember { mutableStateOf(0) }
    val isFavorite = remember(favoriteTick) { lib.isFavorite(d.seriesId) }
    Row(Modifier.padding(vertical = TvDimens.spaceXs), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        PlayButton(resume.label, progress?.fraction ?: 0f) { onPlay(resume.episode) }
        TvIconButton(key = FAVORITE_KEY, icon = if (isFavorite) TvIcon.Heart else TvIcon.HeartOutline, isActive = isFavorite, size = ActionSize, zone = ACTIONS_ZONE, onClick = {
            lib.toggleFavorite(d.seriesId, d.title, d.cover)
            favoriteTick++
            toast.show(if (isFavorite) "已移出收藏" else "已收藏《${d.title}》")
        })
        TvButton(key = INTRO_KEY, text = "简介", zone = ACTIONS_ZONE, onClick = {
            overlays.open(app.iduanju.ui.tv.components.TvOverlaySpec(d.title, "主演：${castLabel(d)}", TvOverlayVariant.Center) { IntroBody(d.desc) })
        })
    }
}

@Composable
private fun PlayButton(label: String, fraction: Float, onClick: () -> Unit) {
    val focus = tvFocus(key = PLAY_KEY, onClick = onClick, shape = DetailActionShape, zone = ACTIONS_ZONE)
    val c = IdjThemeColors
    val bg = Brush.horizontalGradient(listOf(c.accent, Color(0xFFA8DF28)))
    Row(focus.modifier.height(ActionSize).widthIn(min = 168.dp).background(bg, DetailActionShape).padding(horizontal = 22.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceSm)) {
        app.iduanju.ui.tv.components.TvIconView(TvIcon.Play, tint = c.onAccent, size = 18.dp)
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, color = c.onAccent, fontSize = TvDimens.textBody, fontWeight = FontWeight.SemiBold)
            if (fraction > 0f) TvProgressBar(fraction, Modifier.width(96.dp))
        }
    }
}

@Composable
private fun IntroBody(desc: String) {
    val overlays = LocalTvOverlayHost.current
    Column(verticalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
        Text(desc.ifBlank { "暂无简介" }, color = IdjThemeColors.secondary, fontSize = TvDimens.textBody)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd, Alignment.End)) {
            TvButton(key = "intro:close", text = "关闭", onClick = { overlays.closeTop() })
        }
    }
}

/** 选集区：线路 → 区间 → 正序 / 倒序 → 网格；区间默认定位到当前集所在分组，状态按页面记忆保留。 */
@Composable
private fun DetailEpisodes(d: HGSeriesDetail, memory: app.iduanju.ui.tv.focus.TvPageMemory, open: (String) -> Unit, onPlay: (Int) -> Unit) {
    val progress = IdjApp.instance.library.progress(d.seriesId)
    val lines = remember(d) { tvEpisodeLines(d) }
    val picker = TvMemory.stateOf(memory, "picker") { androidx.compose.runtime.mutableStateOf(defaultPickerState(d, progress?.episodeNumber ?: 0)) }
    val total = lines.sumOf { it.episodes.size }.let { if (d.totalEps > 0) d.totalEps else it }
    Column(Modifier.padding(top = TvDimens.spaceXxl), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            TvSectionTitle("全部选集（$total）", Modifier.weight(1f))
            Text(progress?.let { "看到第 ${it.episodeNumber} 集 · " }.orEmpty() + "全${d.totalEps}集", color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
        }
        TvEpisodePicker(lines, picker.value, "detail", progress?.episodeNumber ?: 0, onChange = { picker.value = it }, onPick = { onPlay(it.ep) })
        Spacer(Modifier.height(TvDimens.spaceXxl))
    }
}
