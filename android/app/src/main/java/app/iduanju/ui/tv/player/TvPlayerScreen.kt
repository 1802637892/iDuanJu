package app.iduanju.ui.tv.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import app.iduanju.IdjApp
import app.iduanju.ui.player.PlayerSession
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvOverlayHost
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.LocalTvToast
import app.iduanju.ui.tv.focus.TvFocusRegistry
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageBack
import app.iduanju.ui.tv.focus.TvPageKeys
import app.iduanju.ui.tv.focus.TvToast
import kotlinx.coroutines.delay

private const val TOGGLE_KEY = "player:toggle"

/**
 * 电视端播放页：复用 PlayerSession（加载、线路、续播与进度记录），只重写控件层。
 * 按键分流见 [TvPlayerKeys]；返回键先收起控件，再按一次退出。
 */
@Composable
fun TvPlayerScreen(seriesId: String, startEp: Int) {
    val ctx = LocalContext.current
    val registry = LocalTvRegistry.current
    val scope = rememberCoroutineScope()
    val session = remember(seriesId) { PlayerSession(ctx.applicationContext, seriesId, startEp, null, scope) }
    val keys = remember(session) { TvPlayerKeys(session, registry) }
    val host = LocalTvOverlayHost.current
    val toast = LocalTvToast.current
    var panel by remember { mutableStateOf<TvPlayerPanel?>(null) }
    PlayerLifecycle(session)
    PlayerChromeTiming(keys, session, host) { panel = null }
    ResumeNotice(session, startEp, toast)
    TvPageKeys { keys.handleKey(it) }
    TvPageBack { keys.handleBack() }
    TvPlayerStage(seriesId, startEp, session, keys, panel) { panel = it }
}

@Composable
private fun TvPlayerStage(seriesId: String, startEp: Int, session: PlayerSession, keys: TvPlayerKeys, panel: TvPlayerPanel?, open: (TvPlayerPanel) -> Unit) {
    val toast = LocalTvToast.current
    TvPage(routeKey = "${TvRoutes.PLAYER}/$seriesId/$startEp", modifier = Modifier.fillMaxSize(), initialFocus = { TOGGLE_KEY }) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            TvPlayerSurface(session)
            // 控件隐藏时只降透明度、不移除：焦点节点必须一直存在，遥控器按键才会继续派发到 Compose
            TvPlayerChrome(session, playerHandlers(session, toast, open), Modifier.alpha(if (keys.isChromeVisible) 1f else 0f))
            TvPlayerPanels(session, panel)
        }
    }
}

/** 从记录位置续播时提示「已从 mm:ss 继续播放第 N 集」（原型 handleMetadata）。 */
@Composable
private fun ResumeNotice(session: PlayerSession, startEp: Int, toast: TvToast) {
    val progress = remember(session.seriesId) { IdjApp.instance.library.progress(session.seriesId) }
    val shouldResume = remember(progress) { app.iduanju.ui.tv.shouldResumeAt(progress, startEp) }
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(session.firstFrame) {
        if (!shouldResume || shown || !session.firstFrame || progress == null) return@LaunchedEffect
        shown = true
        toast.show("已从 ${app.iduanju.ui.tv.formatSeconds(progress.seconds)} 继续播放第 ${startEp} 集")
    }
}

@Composable
private fun PlayerLifecycle(session: PlayerSession) {
    val owner = LocalLifecycleOwner.current
    DisposableEffect(session, owner) {
        session.inForeground = { owner.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) }
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_STOP -> { session.player.playWhenReady = false; session.player.pause() }
                Lifecycle.Event.ON_RESUME -> session.syncPlayingState()
                else -> Unit
            }
        }
        owner.lifecycle.addObserver(observer)
        session.start()
        onDispose {
            owner.lifecycle.removeObserver(observer)
            session.release()
        }
    }
}

/** 控件 5 秒无操作后自动隐藏；暂停中或有弹层打开时不隐藏。弹层关闭后面板状态清空。 */
@Composable
private fun PlayerChromeTiming(keys: TvPlayerKeys, session: PlayerSession, host: TvOverlayHost, onOverlayClosed: () -> Unit) {
    LaunchedEffect(host.isShowing) {
        if (!host.isShowing) { onOverlayClosed(); keys.showChrome() }
    }
    LaunchedEffect(keys.isChromeVisible, keys.actionTick, session.playing, host.isShowing) {
        if (!keys.isChromeVisible || !session.playing || host.isShowing) return@LaunchedEffect
        delay(CHROME_HIDE_MS)
        keys.hideChrome()
    }
}

@Composable
private fun playerHandlers(session: PlayerSession, toast: TvToast, open: (TvPlayerPanel) -> Unit): TvPlayerHandlers {
    val lib = IdjApp.instance.library
    return TvPlayerHandlers(
        onEpisodes = { open(TvPlayerPanel.Episodes) },
        onSpeed = { open(TvPlayerPanel.Speed) },
        onQuality = { open(TvPlayerPanel.Quality) },
        onFavorite = {
            val detail = session.detail
            val added = !lib.isFavorite(session.seriesId)
            lib.toggleFavorite(session.seriesId, detail?.title.orEmpty(), detail?.cover.orEmpty())
            toast.show(if (added) "已收藏《${detail?.title.orEmpty()}》" else "已移出收藏")
        },
    )
}

/** 视频表面：media3 PlayerView 铺满，不使用自带控件。 */
@Composable
private fun TvPlayerSurface(session: PlayerSession) {
    AndroidView(
        factory = { ctx ->
            PlayerView(ctx).apply {
                useController = false
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                setShutterBackgroundColor(android.graphics.Color.TRANSPARENT)
                // 遥控器按键全部由 Compose 侧分发：视频表面与其子视图都不参与 Android 的 View 焦点
                isFocusable = false
                isFocusableInTouchMode = false
                descendantFocusability = android.view.ViewGroup.FOCUS_BLOCK_DESCENDANTS
                layoutParams = android.view.ViewGroup.LayoutParams(android.view.ViewGroup.LayoutParams.MATCH_PARENT, android.view.ViewGroup.LayoutParams.MATCH_PARENT)
                player = session.player
            }
        },
        update = { view -> session.videoAspect; if (view.player !== session.player) view.player = session.player },
        onRelease = { it.player = null },
        modifier = Modifier.fillMaxSize(),
    )
}
