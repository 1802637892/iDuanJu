package app.iduanju.ui.tv

import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.navigation.NavHostController
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvOverlayHost
import app.iduanju.ui.tv.components.TvOverlayLayer
import app.iduanju.ui.tv.components.TvToastView
import app.iduanju.ui.tv.focus.LocalTvAtTabRoot
import app.iduanju.ui.tv.focus.LocalTvHooks
import app.iduanju.ui.tv.focus.LocalTvRegistry
import app.iduanju.ui.tv.focus.LocalTvToast
import app.iduanju.ui.tv.focus.RAIL_CATCH_ALL
import app.iduanju.ui.tv.focus.TvFocusEngine
import app.iduanju.ui.tv.focus.TvFocusRegistry
import app.iduanju.ui.tv.focus.TvKeyDispatcher
import app.iduanju.ui.tv.focus.TvKeyHooks
import app.iduanju.ui.tv.focus.TvToast

private const val EXIT_CONFIRM_WINDOW_MS = 2_000L
private const val EXIT_HINT = "再按一次返回键退出"

/**
 * 电视端根组合：侧栏 + 独立 NavHost + 弹层宿主 + 轻提示；根节点的预览按键按原型 app.js 的顺序分发。
 */
@Composable
fun TvApp(activity: ComponentActivity) {
    val registry = remember { TvFocusRegistry() }
    val hooks = remember { TvKeyHooks() }
    val overlays = remember { TvOverlayHost(registry) }
    val toast = remember { TvToast() }
    val nav = rememberNavController()
    val tab = rememberTabState(nav)
    val exit = remember { TvExitGuard(activity, toast) }
    val dispatcher = remember(registry, hooks, overlays) { TvKeyDispatcher(registry, hooks, { overlays.top?.onKey }) { TvFocusEngine.focusContent(registry) } }
    val back: () -> Unit = {
        when {
            overlays.closeTop() -> Unit
            hooks.pageBack?.invoke() == true -> Unit
            !tab.isAtRoot -> nav.popBackStack()
            else -> backAtTabRoot(registry, nav, tab.current, exit)
        }
    }
    BackHandler { back() }
    LaunchedEffect(tab.route) { exit.reset() }
    TvAppShell(TvAppModel(registry, hooks, overlays, toast, nav, tab.current, tab.isAtRoot, dispatcher, back))
}

private class TabState(val route: String, val current: String, val isAtRoot: Boolean)

/** 当前路由与所在一级 Tab；二级页返回后侧栏仍指向最近停留的 Tab。 */
@Composable
private fun rememberTabState(nav: NavHostController): TabState {
    val entry by nav.currentBackStackEntryAsState()
    val route = entry?.destination?.route ?: TvRoutes.HOME
    val isAtRoot = route in TvRoutes.TABS
    val current = if (isAtRoot) route else TvMemoryHolder.lastTab
    if (isAtRoot) TvMemoryHolder.lastTab = route
    return remember(route, current) { TabState(route, current, isAtRoot) }
}

/** TvAppShell 需要的全部状态，避免超长参数列表。 */
private class TvAppModel(
    val registry: TvFocusRegistry, val hooks: TvKeyHooks, val overlays: TvOverlayHost, val toast: TvToast,
    val nav: NavHostController, val currentTab: String, val isAtTabRoot: Boolean,
    val dispatcher: TvKeyDispatcher, val back: () -> Unit,
)

@Composable
private fun TvAppShell(m: TvAppModel) {
    CompositionLocalProvider(
        LocalTvRegistry provides m.registry, LocalTvHooks provides m.hooks,
        LocalTvOverlayHost provides m.overlays, LocalTvToast provides m.toast,
        LocalTvAtTabRoot provides m.isAtTabRoot,
    ) {
        Box(Modifier.fillMaxSize().onPreviewKeyEvent { m.dispatcher.preview(it) { m.back() } }) {
            TvAppBody(m)
            if (m.isAtTabRoot) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomStart) { TvKeyHint() }
            if (m.overlays.isShowing) TvOverlayLayer(m.overlays)
            TvToastView(m.toast)
        }
    }
}

@Composable
private fun TvAppBody(m: TvAppModel) {
    Row(Modifier.fillMaxSize()) {
        if (m.isAtTabRoot && m.registry.pageScope != null) {
            TvRail(m.currentTab) { switchTab(m.nav, m.registry, it, focusContent = true) }
        }
        TvNavHost(m.nav, Modifier.weight(1f).fillMaxSize())
    }
}

/** Tab 根页面的返回：焦点不在侧栏 → 落到侧栏当前 Tab；不在首页 → 回首页并停在侧栏；否则再按一次退出。 */
private fun backAtTabRoot(registry: TvFocusRegistry, nav: NavHostController, currentTab: String, exit: TvExitGuard) {
    if (registry.current?.catchAll !== RAIL_CATCH_ALL) {
        registry.requestFocus(railKey(currentTab))
        return
    }
    if (currentTab != TvRoutes.HOME) {
        switchTab(nav, registry, TvRoutes.HOME, focusContent = false)
        return
    }
    exit.pressAgain()
}

/** 切换一级 Tab，保留各 Tab 的焦点与滚动位置；[focusContent] 为 false 时焦点停在侧栏的目标 Tab 上。 */
fun switchTab(nav: NavHostController, registry: TvFocusRegistry, route: String, focusContent: Boolean) {
    if (!focusContent) {
        registry.skipInitialFocus = true
        registry.pendingRailFocus = railKey(route)
    }
    nav.navigate(route) {
        popUpTo(nav.graph.startDestinationId) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
}

/** 「再按一次返回键退出」：2 秒内再按一次才退出应用（开发说明 §8 第 5 条）。 */
class TvExitGuard(private val activity: ComponentActivity, private val toast: TvToast) {
    private var armedAt = 0L

    fun reset() { armedAt = 0L }

    fun pressAgain() {
        val now = System.currentTimeMillis()
        if (now - armedAt < EXIT_CONFIRM_WINDOW_MS) {
            activity.finish()
            return
        }
        armedAt = now
        toast.show(EXIT_HINT)
    }
}

/** Activity 作用域：最近停留的一级 Tab，二级页返回后侧栏据此恢复当前项。 */
object TvMemoryHolder {
    var lastTab: String = TvRoutes.HOME
}
