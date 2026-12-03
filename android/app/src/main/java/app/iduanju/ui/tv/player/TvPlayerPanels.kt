package app.iduanju.ui.tv.player

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.iduanju.ui.player.PlayerSession
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvMenuOption
import app.iduanju.ui.tv.components.TvOverlaySpec
import app.iduanju.ui.tv.components.TvOverlayVariant
import app.iduanju.ui.tv.detail.TvEpisodePicker
import app.iduanju.ui.tv.detail.TvEpisodePickerState
import app.iduanju.ui.tv.detail.defaultPickerState
import app.iduanju.ui.tv.detail.tvEpisodeLines
import app.iduanju.ui.tv.theme.TvDimens

/** 原版倍速预设。 */
val PLAYER_SPEEDS = listOf(0.75f, 1f, 1.25f, 1.5f, 2f, 3f)
private const val EPISODE_PREFIX = "player-ep"

/** 选集面板：与详情页共用选集组件，打开时聚焦当前集，选中即切集。 */
@Composable
fun TvPlayerPanels(session: PlayerSession, panel: TvPlayerPanel?) {
    val host = LocalTvOverlayHost.current
    when (panel) {
        TvPlayerPanel.Episodes -> EpisodePanel(host, session)
        TvPlayerPanel.Speed -> SpeedMenu(host, session)
        TvPlayerPanel.Quality -> QualityMenu(host, session)
        null -> Unit
    }
}

@Composable
private fun EpisodePanel(host: app.iduanju.ui.tv.components.TvOverlayHost, session: PlayerSession) {
    val detail = session.detail ?: return
    val current = session.episode?.ep ?: 0
    val lines = remember(detail) { tvEpisodeLines(detail) }
    val state = remember(detail, current) { androidx.compose.runtime.mutableStateOf(defaultPickerState(detail, current)) }
    val spec = remember(detail, current) {
        TvOverlaySpec(
            title = "选集 · 共${session.episodes.size}集", subtitle = detail.title, variant = TvOverlayVariant.Side,
            autofocusKey = "$EPISODE_PREFIX:ep:$current",
        ) {
            TvEpisodePicker(lines, state.value, EPISODE_PREFIX, current, onChange = { state.value = it }, onPick = { pick(host, session, it.ep) }, modifier = Modifier.padding(top = TvDimens.spaceMd))
        }
    }
    TvOverlayOnce(host, spec, TvPlayerPanel.Episodes)
}

@Composable
private fun SpeedMenu(host: app.iduanju.ui.tv.components.TvOverlayHost, session: PlayerSession) {
    val options = PLAYER_SPEEDS.map { s ->
        TvMenuOption("speed:$s", app.iduanju.ui.player.speedText(s), isSelected = s == session.speed) { session.applySpeed(s) }
    }
    TvMenuLayer(host, TvPlayerPanel.Speed, "倍速", "选 1.0× 即恢复原速", options)
}

@Composable
private fun QualityMenu(host: app.iduanju.ui.tv.components.TvOverlayHost, session: PlayerSession) {
    val qualities = session.streams.map { s ->
        TvMenuOption("quality:${s.streamId}", s.quality ?: "自动", detail = s.quality, isSelected = s.streamId == session.stream?.streamId) { session.selectStream(s) }
    }
    val lines = session.lines.mapIndexed { index, line ->
        TvMenuOption("line:${line.id}", line.name, detail = if (index == session.currentLineIndex) "当前线路" else "${line.episodes.size} 集", isSelected = index == session.currentLineIndex) { session.selectLine(index) }
    }
    val options = (qualities + lines).ifEmpty { listOf(TvMenuOption("quality:none", "自动", isSelected = true) {}) }
    TvMenuLayer(host, TvPlayerPanel.Quality, "画质与线路", "切换后保持集数与进度", options)
}

private fun pick(host: app.iduanju.ui.tv.components.TvOverlayHost, session: PlayerSession, episode: Int) {
    host.closeTop()
    val index = session.episodes.indexOfFirst { it.ep == episode }
    if (index >= 0) session.select(index)
}

/** 面板正在显示时注册到弹层宿主；关闭后由页面把 panel 置空。 */
@Composable
private fun TvPanelLayer(host: app.iduanju.ui.tv.components.TvOverlayHost, spec: TvOverlaySpec, panel: TvPlayerPanel) {
    TvOverlayOnce(host, spec, panel)
}

@Composable
private fun TvMenuLayer(host: app.iduanju.ui.tv.components.TvOverlayHost, panel: TvPlayerPanel, title: String, subtitle: String, options: List<TvMenuOption>) {
    val selected = options.firstOrNull { it.isSelected }?.key
    TvOverlayOnce(host, TvOverlaySpec(title, subtitle, autofocusKey = selected?.let { "menu:$it" }) { app.iduanju.ui.tv.components.TvMenuList(title, options) }, panel)
}

/** 只在面板首次出现时打开弹层；弹层被关闭（返回键 / 选项）后通知页面。 */
@Composable
private fun TvOverlayOnce(host: app.iduanju.ui.tv.components.TvOverlayHost, spec: TvOverlaySpec, panel: TvPlayerPanel) {
    androidx.compose.runtime.LaunchedEffect(panel, spec) { if (host.top?.spec !== spec) host.open(spec) }
}
