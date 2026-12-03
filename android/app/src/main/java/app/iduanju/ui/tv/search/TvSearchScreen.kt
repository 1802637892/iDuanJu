package app.iduanju.ui.tv.search

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.iduanju.IdjApp
import app.iduanju.ui.Routes
import app.iduanju.ui.theme.IdjThemeColors
import app.iduanju.ui.tv.TvKey
import app.iduanju.ui.tv.TvRoutes
import app.iduanju.ui.tv.TvKeys
import app.iduanju.ui.tv.components.LocalTvOverlayHost
import app.iduanju.ui.tv.components.TvIcon
import app.iduanju.ui.tv.components.TvIconView
import app.iduanju.ui.tv.components.TvButton
import app.iduanju.ui.tv.components.openTextEntry
import app.iduanju.ui.tv.components.TvTextEntrySpec
import app.iduanju.ui.tv.focus.LocalTvCatchAll
import app.iduanju.ui.tv.focus.LocalTvHooks
import app.iduanju.ui.tv.focus.LocalTvNavigate
import app.iduanju.ui.tv.focus.TvPage
import app.iduanju.ui.tv.focus.TvPageKeys
import app.iduanju.ui.tv.focus.TvPageShell
import app.iduanju.ui.tv.source.TvSource
import app.iduanju.ui.tv.source.TvSourceRepo
import app.iduanju.ui.tv.theme.TvDimens
import kotlinx.coroutines.launch

private const val DEFAULT_PLACEHOLDER = "搜索短剧 / 演员"
private const val SIDE_WIDTH_DP = 256

/**
 * 搜索 Tab（原型 search.js）：左栏输入框 + 联想，右栏秒选片源条 + 落地页 / 实时结果。
 * 中文输入用系统输入法加联想（开发说明 §8 第 3 条）；历史搜索、搜索发现、秒选片源沿用原型。
 */
@Composable
fun TvSearchScreen(vm: TvSearchState = viewModel()) {
    val sources = remember { TvSourceRepo.enabled() }
    val navigate = LocalTvNavigate.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val open: (String) -> Unit = { vm.rememberQuery(); navigate(Routes.detail(it)) }
    LaunchedEffect(Unit) { vm.loadHot() }
    SearchAutoSubmit(vm, sources)
    TvPage(routeKey = TvRoutes.SEARCH, initialFocus = { FIELD_KEY }) {
        SearchEditingKeys(vm)
        TvPageShell {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(TvDimens.spaceXxl)) {
                SearchSide(vm, sources) { scope.launch { vm.search(sources) } }
                SearchMain(vm, sources, open, Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun SearchSide(vm: TvSearchState, sources: List<TvSource>, onSubmit: () -> Unit) {
    CompositionLocalProvider(LocalTvCatchAll provides SEARCH_SIDE) {
        Column(Modifier.width(SIDE_WIDTH_DP.dp)) {
            SearchField(vm, placeholderFor(vm.activeSource(sources), sources.size), onSubmit)
            Text("OK 调起系统输入法 · 输入时实时搜索；没有输入法时用屏幕键盘输入英文与数字", color = IdjThemeColors.text.copy(alpha = 0.64f), fontSize = TvDimens.textSmall, modifier = Modifier.padding(top = TvDimens.spaceSm))
            ScreenKeyboardButton(vm, sources)
            SearchSuggestions(vm) { vm.query = it }
        }
    }
}

/** 系统输入法不可用时的兜底：屏幕键盘（英文与数字），完成后立即搜索。 */
@Composable
private fun ScreenKeyboardButton(vm: TvSearchState, sources: List<TvSource>) {
    val host = LocalTvOverlayHost.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val onClick = {
        openTextEntry(host, TvTextEntrySpec(title = "搜索", value = vm.query, placeholder = "输入英文或数字关键词") { text ->
            vm.query = text
            scope.launch { vm.search(sources) }
        })
    }
    TvButton("search:keyboard", "屏幕键盘", onClick, zone = "search:side", icon = { TvIconView(TvIcon.Grid, tint = IdjThemeColors.secondary) })
}

@Composable
private fun SearchMain(vm: TvSearchState, sources: List<TvSource>, open: (String) -> Unit, modifier: Modifier) {
    CompositionLocalProvider(LocalTvCatchAll provides SEARCH_MAIN) {
        Column(modifier) {
            SearchSourceStrip(vm, sources)
            SearchContent(vm, sources, open)
        }
    }
}

@Composable
private fun SearchContent(vm: TvSearchState, sources: List<TvSource>, open: (String) -> Unit) {
    val host = LocalTvOverlayHost.current
    if (vm.query.isNotBlank()) { SearchResults(vm, sources, onOpen = open); return }
    SearchLanding(vm, onPick = { vm.query = it }, onOpen = open, onClearHistory = { confirmClearHistory(host) })
}

/** 清空历史搜索需要确认（原型 confirmClearHistory）。 */
private fun confirmClearHistory(host: app.iduanju.ui.tv.components.TvOverlayHost) {
    host.confirm(title = "删除全部历史搜索？", message = "删除后无法恢复，搜索发现与实时排行不受影响。", confirmLabel = "全部删除") { IdjApp.instance.library.clearSearch() }
}

/** 输入法打开时：返回键收起输入法并回到搜索框（输入法自己消费的返回不会到这里），方向键交给输入框。 */
@Composable
private fun SearchEditingKeys(vm: TvSearchState) {
    val hooks = LocalTvHooks.current
    val keyboard = LocalSoftwareKeyboardController.current
    val focusManager = LocalFocusManager.current
    hooks.skipDirectionKeys = vm.isEditing
    TvPageKeys { event ->
        if (!vm.isEditing || TvKeys.from(event) != TvKey.Back || !TvKeys.isKeyDown(event)) return@TvPageKeys false
        vm.isEditing = false
        keyboard?.hide()
        focusManager.clearFocus()
        true
    }
    LaunchedEffect(vm.isEditing) { if (!vm.isEditing) { keyboard?.hide(); focusManager.clearFocus() } }
}

/** 原版占位：选定片源时为「搜索 X（共 N 个片源）」。 */
private fun placeholderFor(source: TvSource?, count: Int): String =
    if (source != null) "搜索 ${source.name}（共 $count 个片源）" else DEFAULT_PLACEHOLDER
