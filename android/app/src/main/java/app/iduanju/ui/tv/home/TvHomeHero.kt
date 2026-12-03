package app.iduanju.ui.tv.home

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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberUpdatedState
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
import app.iduanju.ui.tv.TvKey
import app.iduanju.ui.tv.TvKeys
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvProgressBar
import app.iduanju.ui.tv.components.TvTagRow
import app.iduanju.ui.tv.focus.TvFocusRegistry
import app.iduanju.ui.tv.focus.tvFocus
import app.iduanju.ui.tv.theme.TvDimens
import app.iduanju.ui.tv.tvResumeTarget
import coil.compose.AsyncImage
import kotlinx.coroutines.delay

const val HERO_KEY_DETAIL = "home:hero:detail"
const val HERO_KEY_PLAY = "home:hero:play"
const val HERO_ZONE = "home:hero"
const val HERO_AUTOPLAY_MS = 6_000L
const val HERO_PICKS = 5
private const val HERO_SIDE_ROWS = 3
private const val HERO_POSTER_WIDTH_DP = 132
private val HeroShape = RoundedCornerShape(TvDimens.heroRadius)
private val CardBorder = Color.White.copy(alpha = 0.11f)

/** Hero 轮播的按键：第一个按钮按左切上一部（第一部时交还焦点引擎以便进入侧栏），最后一个按钮按右切下一部。 */
fun handleHeroKey(event: androidx.compose.ui.input.key.KeyEvent, state: TvHomeState, registry: TvFocusRegistry, count: Int): Boolean {
    val key = TvKeys.from(event) ?: return false
    if (!TvKeys.isKeyDown(event)) return true
    if (count <= 1) return false
    val current = registry.currentKey
    val isPrevious = key == TvKey.Move(TvKey.Direction.Left) && current == HERO_KEY_DETAIL && state.heroIndex > 0
    val isNext = key == TvKey.Move(TvKey.Direction.Right) && current == HERO_KEY_PLAY
    if (!isPrevious && !isNext) return false
    state.heroIndex = ((state.heroIndex + if (isNext) 1 else -1) + count) % count
    return true
}

/** 6 秒自动轮播：焦点在 Hero 内、页面不可见或有弹层时暂停。 */
@Composable
fun HeroAutoplay(state: TvHomeState, registry: TvFocusRegistry, count: Int, isPaused: Boolean) {
    val focus = registry.currentKey
    val inHero = focus == HERO_KEY_DETAIL || focus == HERO_KEY_PLAY
    LaunchedEffect(count, state.heroIndex, inHero, isPaused) {
        if (count <= 1 || inHero || isPaused) return@LaunchedEffect
        delay(HERO_AUTOPLAY_MS)
        state.heroIndex = (state.heroIndex + 1) % count
    }
}

/** Hero 行：左侧海报 + 信息与双按钮，右侧「热播速览」（只展示，不可聚焦）。 */
@Composable
fun TvHomeHero(picks: List<HGSeries>, index: Int, boardTitle: String, navUpKey: String, onOpen: (String) -> Unit, onPlay: (String, Int) -> Unit) {
    val show = picks[index.coerceIn(0, picks.lastIndex)]
    val isSolo = picks.size <= 1
    Row(Modifier.fillMaxWidth().padding(top = TvDimens.spaceLg), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceLg)) {
        HeroCard(show, index, boardTitle, navUpKey, onOpen, onPlay, Modifier.weight(16f))
        if (!isSolo) HeroSide(picks, index, boardTitle, Modifier.weight(9f))
    }
}

@Composable
private fun HeroCard(show: HGSeries, index: Int, boardTitle: String, navUpKey: String, onOpen: (String) -> Unit, onPlay: (String, Int) -> Unit, modifier: Modifier) {
    val c = IdjThemeColors
    val resume = tvResumeTarget(show.seriesId, show.episodeCount)
    Row(
        modifier.fillMaxWidth().clip(HeroShape).background(Brush.horizontalGradient(listOf(Color.Black.copy(alpha = 0.32f), Color.Black.copy(alpha = 0.62f))), HeroShape)
            .border(1.dp, CardBorder, HeroShape).padding(TvDimens.spaceLg),
        horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXl),
    ) {
        HeroPoster(show)
        Column(Modifier.weight(1f).padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXs)) {
            HeroInfo(show, index, boardTitle)
            Spacer(Modifier.weight(1f))
            HeroActions(show, resume, navUpKey, onOpen, onPlay)
        }
    }
}

@Composable
private fun HeroPoster(show: HGSeries) {
    Box(Modifier.width(HERO_POSTER_WIDTH_DP.dp).aspectRatio(3f / 4f).clip(RoundedCornerShape(TvDimens.posterRadius)).background(IdjThemeColors.elevated)) {
        if (show.cover.isNotBlank()) AsyncImage(show.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

/** 「榜名 · TOP n」小标题、剧名、标签与两行信息。 */
@Composable
private fun HeroInfo(show: HGSeries, index: Int, boardTitle: String) {
    val c = IdjThemeColors
    Text("✦ $boardTitle · TOP ${index + 1}", color = c.accentWarm, fontSize = TvDimens.textMeta, fontWeight = FontWeight.ExtraBold)
    Text(show.title, color = c.text, fontSize = TvDimens.textHero, fontWeight = FontWeight.ExtraBold, maxLines = 2)
    TvTagRow(show.tags)
    Text(HomeFmt.metaLine(show), color = c.text.copy(alpha = 0.74f), fontSize = TvDimens.textMeta, maxLines = 1)
    Text(listOfNotNull(show.tags.firstOrNull(), HomeFmt.progress(show)).joinToString(" · "), color = c.text.copy(alpha = 0.74f), fontSize = TvDimens.textMeta, maxLines = 1)
}

/** 双按钮：查看详情 + 播放（三态文案，有进度时嵌一条进度条）；上移固定回到选中的子榜。 */
@Composable
private fun HeroActions(show: HGSeries, resume: app.iduanju.ui.tv.TvResumeTarget, navUpKey: String, onOpen: (String) -> Unit, onPlay: (String, Int) -> Unit) {
    val sid = show.seriesId
    val focus = tvFocus(key = HERO_KEY_PLAY, onClick = { onPlay(sid, resume.episode) }, shape = RoundedCornerShape(50), zone = HERO_ZONE, nav = mapOf(TvKey.Direction.Up to navUpKey))
    val accent = Brush.horizontalGradient(listOf(IdjThemeColors.accent, Color(0xFFA8DF28)))
    Row(horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd), verticalAlignment = Alignment.CenterVertically) {
        TvButton(key = HERO_KEY_DETAIL, text = "查看详情", onClick = { onOpen(sid) }, zone = HERO_ZONE, nav = mapOf(TvKey.Direction.Up to navUpKey))
        Row(
            focus.modifier.height(TvDimens.controlHeight).background(accent, RoundedCornerShape(50)).padding(horizontal = TvDimens.spaceXl),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceSm),
        ) {
            TvIconView(TvIcon.Play, tint = IdjThemeColors.onAccent, size = 18.dp)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(resume.label, color = IdjThemeColors.onAccent, fontSize = TvDimens.textBody, fontWeight = FontWeight.SemiBold)
                if (resume.progress != null) TvProgressBar(resume.progress?.fraction ?: 0f, Modifier.width(96.dp))
            }
        }
    }
}

/** 「热播速览」：当前之后的几部，顺序与按右键切换的顺序一致。 */
@Composable
private fun HeroSide(picks: List<HGSeries>, index: Int, boardTitle: String, modifier: Modifier) {
    val c = IdjThemeColors
    val rows = minOf(HERO_SIDE_ROWS, picks.size - 1)
    val upcoming = List(rows) { offset -> picks[(index + offset + 1) % picks.size] }
    Column(
        modifier.clip(HeroShape).background(Color.White.copy(alpha = 0.055f), HeroShape).border(1.dp, CardBorder, HeroShape).padding(TvDimens.spaceLg),
        verticalArrangement = Arrangement.spacedBy(TvDimens.spaceSm),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceSm)) {
            Text("热播速览", color = c.text, fontSize = TvDimens.textBody, fontWeight = FontWeight.Bold)
            Text(boardTitle, color = c.secondary, fontSize = TvDimens.textSmall)
            Spacer(Modifier.weight(1f))
            Text("◀ ▶ 切换", color = c.secondary, fontSize = TvDimens.textSmall)
        }
        upcoming.forEachIndexed { offset, show -> HeroSideRow(show, (index + offset + 1) % picks.size + 1) }
    }
}

@Composable
private fun HeroSideRow(show: HGSeries, rank: Int) {
    val c = IdjThemeColors
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Box(Modifier.size(29.dp, 38.dp).clip(RoundedCornerShape(TvDimens.tagRadius)).background(c.elevated))
        Text(rank.toString(), color = c.accent, fontSize = TvDimens.textMeta, fontWeight = FontWeight.ExtraBold, modifier = Modifier.width(14.dp))
        Column {
            Text(show.title, color = c.text, fontSize = TvDimens.textMeta, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Text(HomeFmt.meta(show), color = c.secondary, fontSize = TvDimens.textSmall, maxLines = 1)
        }
    }
}
