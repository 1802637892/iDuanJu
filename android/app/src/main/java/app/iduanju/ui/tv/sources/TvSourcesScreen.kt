package app.iduanju.ui.tv.sources

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.iduanju.IdjApp
import app.iduanju.plugin.PluginStore
import app.iduanju.ui.player.PlayerPrefs
import app.iduanju.ui.player.speedText
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvChip
import app.iduanju.ui.tv.components.TvGroupHeader
import app.iduanju.ui.tv.components.TvHealthCard
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvListRow
import app.iduanju.ui.tv.components.TvListGroup
import app.iduanju.ui.tv.components.TvMenuOption
import app.iduanju.ui.tv.components.TvToggleSwitch
import app.iduanju.ui.tv.components.openTextEntry
import app.iduanju.ui.tv.focus.LocalTvToast
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.theme.TvDimens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import androidx.compose.ui.platform.LocalContext

private const val ASIDE_WIDTH_DP = 240
private const val VERSION_PREFIX = "v"
private val KIND_ORDER = listOf("短剧", "长视频", "采集站", "小说", "漫画", "音乐")

private val KIND_ICONS = mapOf("短剧" to TvIcon.Bolt, "长视频" to TvIcon.Movie, "采集站" to TvIcon.Dns, "video" to TvIcon.Movie, "shortdrama" to TvIcon.Bolt, "novel" to TvIcon.File, "comic" to TvIcon.File, "music" to TvIcon.Play)

/** 片源管理（原型 sources.js）：健康概览、按类型分组的开关（整组全开 / 全停）、从网址添加、播放设置。 */
@Composable
fun TvSourcesScreen() {
    val plugins = IdjApp.instance.plugins.plugins
    TvPage(routeKey = TvRoutes.SOURCES, initialFocus = { plugins.firstOrNull()?.let { "sources:toggle:${it.id}" } ?: "sources:add:url" }) {
        TvPageShell {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXxl)) {
                SourcesAside(plugins)
                SourcesMain(plugins, Modifier.weight(1f))
            }
        }
    }
}

/** 右栏：按类型分组的开关、添加片源、播放设置。 */
@Composable
private fun SourcesMain(plugins: List<PluginStore.Installed>, modifier: Modifier) {
    val toast = LocalTvToast.current
    val host = LocalTvOverlayHost.current
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val speed = remember { mutableStateOf(PlayerPrefs.getSpeed(ctx)) }
    val autoNext = remember { mutableStateOf(PlayerPrefs.getAutoNext(ctx)) }
    val onInstall: (String) -> Unit = { url -> scope.launch { install(url, toast) } }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(TvDimens.spaceXl)) {
        pluginGroups(plugins).forEach { (kind, list) -> KindGroup(kind, list, toast) }
        AddSection(host, onInstall)
        PlaybackSection(speed, autoNext, ctx, host, toast)
    }
}

private suspend fun install(url: String, toast: app.iduanju.ui.tv.focus.TvToast) {
    val text = url.trim()
    if (text.isEmpty()) return
    val message = withContext(Dispatchers.IO) {
        runCatching {
            val body = PluginStore.download(text)
            if (body.isBlank()) "下载失败，请检查地址" else "已安装「${IdjApp.instance.plugins.install(body, "manual").name}」"
        }.getOrElse { (it as? app.iduanju.core.plugin.PluginException)?.friendly ?: (it.message ?: "安装失败") }
    }
    toast.show(message)
}

/** 左栏：标题、说明与健康卡。 */
@Composable
private fun SourcesAside(plugins: List<PluginStore.Installed>) {
    val c = IdjThemeColors
    val enabled = plugins.count { it.enabled }
    val subscription = plugins.count { it.origin.startsWith("订阅") }
    Column(Modifier.width(ASIDE_WIDTH_DP.dp), verticalArrangement = Arrangement.spacedBy(TvDimens.spaceMd)) {
        Text("片源管理", color = c.text, fontSize = TvDimens.textDisplay, fontWeight = FontWeight.ExtraBold)
        Text("启用或停用片源会立即影响首页频道、搜索和找剧。插件在独立沙箱中运行，彼此的 Cookie 与存储互相隔离。", color = c.secondary, fontSize = TvDimens.textMeta)
        TvHealthCard("$enabled/${plugins.size}", "已启用")
        TvHealthCard("0", "可更新")
        TvHealthCard("$subscription", "订阅源")
    }
}

private fun pluginGroups(plugins: List<PluginStore.Installed>): List<Pair<String, List<PluginStore.Installed>>> =
    plugins.groupBy { kindLabel(it) }.entries.sortedBy { (kind, _) -> KIND_ORDER.indexOf(kind).takeIf { it >= 0 } ?: KIND_ORDER.size }.map { it.key to it.value }

private fun kindLabel(p: PluginStore.Installed): String = when (p.type) { "video" -> "长视频"; "shortdrama" -> "短剧"; "comic" -> "漫画"; "novel" -> "小说"; "music" -> "音乐"; else -> p.type }

/** 按类型分组：标题 + 全开 / 全停，组内每行可聚焦，OK 切换且焦点不动。 */
@Composable
private fun KindGroup(kind: String, list: List<PluginStore.Installed>, toast: app.iduanju.ui.tv.focus.TvToast) {
    val plugins = IdjApp.instance.plugins
    val zone = "sources:list:$kind"
    Column {
        TvGroupHeader("$kind · ${list.size}", actions = {
            TvChip("sources:group:$kind:on", "全开", { plugins.setEnabledBatch(list.map { it.id }.toSet(), true); toast.show("已全部启用 ${list.size} 个片源") })
            TvChip("sources:group:$kind:off", "全停", { plugins.setEnabledBatch(list.map { it.id }.toSet(), false); toast.show("已全部停用 ${list.size} 个片源") })
        })
        TvListGroup { list.forEach { p -> SourceRow(p, kind, toast) } }
    }
}

/** 片源行：名称 +「可更新」徽标、版本 · 来源 · 状态，右侧开关；OK 切换，焦点不动。 */
@Composable
private fun SourceRow(p: PluginStore.Installed, kind: String, toast: app.iduanju.ui.tv.focus.TvToast) {
    val plugins = IdjApp.instance.plugins
    val version = p.version.takeIf { it.startsWith(VERSION_PREFIX) || it.isEmpty() } ?: VERSION_PREFIX + p.version
    val subtitle = "$version · ${p.origin} · ${if (p.enabled) "已启用" else "已停用"}"
    TvListRow(key = "sources:toggle:${p.id}", title = p.name, onClick = { plugins.setEnabled(p.id, !p.enabled); toast.show("${if (!p.enabled) "已启用" else "已停用"}「${p.name}」") },
        icon = KIND_ICONS[p.type] ?: TvIcon.Extension, subtitle = subtitle, zone = "sources:list:$kind",
        trailing = { TvToggleSwitch(p.enabled) })
}

/** 添加片源：电视上没有文件管理器，用屏幕键盘输入网址下载插件包。 */
@Composable
private fun AddSection(host: app.iduanju.ui.tv.components.TvOverlayHost, onInstall: (String) -> Unit) {
    val spec = app.iduanju.ui.tv.components.TvTextEntrySpec(title = "从网址添加片源", placeholder = "插件包或订阅的 http(s) 地址", snippets = listOf("https://", "http://"), onSubmit = onInstall)
    Column {
        TvGroupHeader("添加片源")
        TvListGroup { TvListRow("sources:add:url", "从网址添加", { openTextEntry(host, spec) }, icon = TvIcon.Link, subtitle = "输入插件包或订阅地址") }
    }
}

/** 播放设置：默认倍速（菜单）与自动连播（行内开关）。 */
@Composable
private fun PlaybackSection(speed: androidx.compose.runtime.MutableState<Float>, autoNext: androidx.compose.runtime.MutableState<Boolean>, ctx: android.content.Context, host: app.iduanju.ui.tv.components.TvOverlayHost, toast: app.iduanju.ui.tv.focus.TvToast) {
    Column {
        TvGroupHeader("播放设置")
        TvListGroup {
            TvListRow("sources:speed", "默认倍速", { openSpeedMenu(host, speed, ctx) }, icon = TvIcon.Speed, trailing = { ValueTrailing(speedText(speed.value)) })
            TvListRow("sources:autonext", "自动连播", { autoNext.value = !autoNext.value; PlayerPrefs.setAutoNext(ctx, autoNext.value); toast.show(if (autoNext.value) "已开启自动连播" else "已关闭自动连播") },
                icon = TvIcon.SkipNext, subtitle = "播完自动进入下一集", trailing = { TvToggleSwitch(autoNext.value) })
        }
    }
}

private fun openSpeedMenu(host: app.iduanju.ui.tv.components.TvOverlayHost, speed: androidx.compose.runtime.MutableState<Float>, ctx: android.content.Context) {
    host.menu("默认倍速", "选 1.0× 即恢复原速", app.iduanju.ui.tv.player.PLAYER_SPEEDS.map { s ->
        TvMenuOption("speed:$s", speedText(s), isSelected = s == speed.value) { speed.value = s; PlayerPrefs.setSpeed(ctx, s) }
    })
}

@Composable
private fun ValueTrailing(text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceMd), verticalAlignment = Alignment.CenterVertically) {
        Text(text, color = IdjThemeColors.secondary, fontSize = TvDimens.textMeta)
        TvIconView(TvIcon.ChevronRight, tint = IdjThemeColors.secondary)
    }
}
