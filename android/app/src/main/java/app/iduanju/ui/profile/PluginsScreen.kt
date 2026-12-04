package app.iduanju.ui.profile

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.iduanju.IdjApp
import app.iduanju.core.cms.CMSSite
import app.iduanju.core.plugin.PluginException
import app.iduanju.core.plugin.PluginManifest
import app.iduanju.core.plugin.PluginSubscription
import app.iduanju.data.CMSStore
import app.iduanju.plugin.PluginAccountManager
import app.iduanju.plugin.PluginStore
import app.iduanju.tvbox.ImportResult
import app.iduanju.ui.components.CheckRow
import app.iduanju.ui.components.GlassConfirm
import app.iduanju.ui.components.GlassMenu
import app.iduanju.ui.components.GlassMenuDivider
import app.iduanju.ui.components.GlassMenuItem
import app.iduanju.ui.components.GlassSearchField
import app.iduanju.ui.components.GlassSpinner
import app.iduanju.ui.components.GlassSwitch
import app.iduanju.ui.components.GlassTextField
import app.iduanju.ui.components.GlassToast
import app.iduanju.ui.components.Hairline
import app.iduanju.ui.components.Motion
import app.iduanju.ui.components.PillButton
import app.iduanju.ui.components.PillTone
import app.iduanju.ui.components.PlainIconButton
import app.iduanju.ui.components.dsCard
import app.iduanju.ui.components.glassSurface
import app.iduanju.ui.components.rowClick
import app.iduanju.ui.theme.IdjColors
import app.iduanju.ui.theme.IdjThemeColors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private enum class PluginWorkbenchMode(val label: String) {
    WORKBENCH("频道工作台"),
    SUBS("订阅"),
    CMS("采集站"),
}

private data class BucketStyle(val key: String, val label: String, val icon: ImageVector, val tint: Color)

private val BUCKET_ORDER = listOf("shortdrama", "novel", "comic", "music", "video", "live", "other")

private fun bucketKeyFor(type: String): String = when (type) {
    "shortdrama", "novel", "comic", "music", "video", "live" -> type
    else -> "other"
}

private fun bucketStyle(c: IdjColors, key: String): BucketStyle = when (key) {
    "shortdrama" -> BucketStyle(key, "短剧", Icons.Outlined.Bolt, c.accent)
    "novel" -> BucketStyle(key, "小说", Icons.AutoMirrored.Outlined.MenuBook, if (c.dark) Color(0xFF60A5FA) else Color(0xFF2563EB))
    "comic" -> BucketStyle(key, "漫画", Icons.Outlined.CollectionsBookmark, if (c.dark) Color(0xFFA78BFA) else Color(0xFF7C3AED))
    "music" -> BucketStyle(key, "音乐", Icons.Outlined.MusicNote, c.favorite)
    "video" -> BucketStyle(key, "长视频", Icons.Outlined.Movie, c.accentWarm)
    "live" -> BucketStyle(key, "直播", Icons.Outlined.LiveTv, c.danger)
    else -> BucketStyle(key, "其他", Icons.Outlined.Extension, c.secondary)
}

/**
 * Scheme B (频道折叠工作台) Plugin Management — scales cleanly to hundreds of plugins and dozens of subscriptions:
 * - Compact top bar (`检查更新` + `+` import menu)
 * - 3-card Health Overview strip (`已启用/总计`, `可更新`, `订阅源`)
 * - Mode switcher (`频道工作台` | `订阅` | `采集站`) + floating batch bar
 * - True LazyColumn virtualization: every bucket header and expanded plugin row is its own lazy item
 * - Two-level Subscription Center: summary cards on Level 1, drill-down searchable/filterable detail on Level 2
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun PluginsScreen(onBack: () -> Unit) {
    val c = IdjThemeColors
    val ia = IdjApp.instance
    val store = ia.plugins
    val cms = ia.cms
    val adult = cms.adultUnlocked
    val accounts = ia.pluginAccounts
    val scope = rememberCoroutineScope()
    val ctx = androidx.compose.ui.platform.LocalContext.current

    val bundled by produceState(emptyList<Pair<String, PluginManifest>>()) {
        value = withContext(Dispatchers.IO) { store.bundledManifests() }
    }

    var mode by remember { mutableStateOf(PluginWorkbenchMode.WORKBENCH) }
    var selectedSubUrl by remember { mutableStateOf<String?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var dialog by remember { mutableStateOf<String?>(null) }
    var addMenuOpen by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf<Pair<String, String>?>(null) }
    var confirmBatchDelete by remember { mutableStateOf(false) }
    var loginPluginId by remember { mutableStateOf<String?>(null) }
    var viewingLogPlugin by remember { mutableStateOf<Pair<String, String>?>(null) }
    var managingDomainsPlugin by remember { mutableStateOf<Pair<String, String>?>(null) }

    var search by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf("all") }
    var batchMode by remember { mutableStateOf(false) }
    val selectedIds = remember { mutableStateListOf<String>() }
    val collapsedBuckets = remember { mutableStateListOf<String>() }
    val autoCollapsedBuckets = remember { mutableStateListOf<String>() }

    var subListSearch by remember { mutableStateOf("") }
    var subListFilter by remember { mutableStateOf("all") }
    var subDetailSearch by remember { mutableStateOf("") }
    var subDetailType by remember { mutableStateOf("all") }
    var subDetailState by remember { mutableStateOf("all") }

    var cmsSearch by remember { mutableStateOf("") }
    var cmsFilter by remember { mutableStateOf("all") }

    fun report(ok: String?, err: String?) {
        message = ok ?: err
        error = ok == null
        message?.let { GlassToast.show(it, long = true) }
    }

    fun run(work: suspend () -> String) {
        busy = true; message = null
        scope.launch {
            try { report(withContext(Dispatchers.IO) { work() }, null) }
            catch (e: PluginException) { report(null, e.friendly) }
            catch (e: Exception) { report(null, e.message ?: "失败") }
            busy = false
        }
    }

    suspend fun describe(r: PluginStore.Pasted) = when (r) {
        is PluginStore.Pasted.Plugin -> "已安装「${r.rec.name}」${r.rec.version}"
        is PluginStore.Pasted.Subscription -> {
            withContext(Dispatchers.Main) { mode = PluginWorkbenchMode.SUBS }
            "已添加订阅（${r.sub.plugins.size} 个插件 / ${r.sub.cms.size} 个采集站），点击订阅按分类挑装"
        }
        is PluginStore.Pasted.TVBox -> when (val t = withContext(Dispatchers.Main) { IdjApp.instance.tvbox.importText(r.source) }) {
            is ImportResult.Imported -> "已导入 TVBox 配置「${t.repo.name}」（${t.repo.sites.size} 个站点 / ${t.repo.lives.size} 个直播），在 TVBox 页使用"
            is ImportResult.Depot -> "已添加多仓「${t.depot.name}」（${t.depot.entries.size} 个配置），在 TVBox 页选择"
            is ImportResult.Attachment -> "已保存「${t.name}」，供本地 TVBox 配置引用"
        }
    }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) run {
            if (uris.size == 1) {
                val uri = uris.first()
                val rawBytes = ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: error("读取文件失败")
                if (app.iduanju.data.AppBackup.isBackupData(rawBytes)) {
                    return@run app.iduanju.data.AppBackup.restore(ctx, rawBytes).toastText
                }
                val text = rawBytes.toString(Charsets.UTF_8)
                val name = ctx.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cur -> if (cur.moveToFirst()) cur.getString(0) else null }
                describe(store.interpret(text, "file", name?.substringBeforeLast('.')))
            } else {
                var ok = 0; var failed = 0
                for (uri in uris) {
                    runCatching {
                        val rawBytes = ctx.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: error("读取文件失败")
                        if (app.iduanju.data.AppBackup.isBackupData(rawBytes)) {
                            app.iduanju.data.AppBackup.restore(ctx, rawBytes)
                        } else {
                            val text = rawBytes.toString(Charsets.UTF_8)
                            val name = ctx.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cur -> if (cur.moveToFirst()) cur.getString(0) else null }
                            describe(store.interpret(text, "file", name?.substringBeforeLast('.')))
                        }
                    }.onSuccess { ok++ }.onFailure { failed++ }
                }
                "批量导入完成：成功 $ok 个" + if (failed > 0) "，失败 $failed 个" else ""
            }
        }
    }

    val installed = store.plugins.filter { !it.adult || adult }
    val hiddenAdultCount = store.plugins.size - installed.size
    val installedById = installed.associateBy { it.id }

    val updatesMap = remember(store.plugins.toList(), store.subscriptions.toList(), adult) {
        val map = LinkedHashMap<String, Pair<String, PluginSubscription.Entry>>()
        for (sub in store.subscriptions) {
            for (e in sub.plugins) {
                if (e.adult == true && !adult) continue
                val inst = installedById[e.id] ?: continue
                val ver = e.version ?: continue
                if (PluginManifest.compare(ver, inst.version) > 0) {
                    val prev = map[e.id]?.second?.version
                    if (prev == null || PluginManifest.compare(ver, prev) > 0) {
                        map[e.id] = sub.url to e
                    }
                }
            }
        }
        map
    }

    val subPresenceCount = remember(store.subscriptions.toList(), adult) {
        val counts = HashMap<String, Int>()
        for (sub in store.subscriptions) {
            for (id in sub.plugins.filter { it.adult != true || adult }.map { it.id }.toSet()) {
                counts[id] = (counts[id] ?: 0) + 1
            }
        }
        counts
    }

    LaunchedEffect(installed.map { it.id }) {
        val valid = installed.map { it.id }.toSet()
        selectedIds.removeAll { it !in valid }
    }

    val activeSub = selectedSubUrl?.let { u -> store.subscriptions.firstOrNull { it.url == u } }
    LaunchedEffect(activeSub) { if (selectedSubUrl != null && activeSub == null) selectedSubUrl = null }
    BackHandler(enabled = selectedSubUrl != null) { selectedSubUrl = null }

    val visibleCms = cms.sites.filter { !it.adult || adult }
    val showCmsTab = ia.settings.enableCMS || visibleCms.isNotEmpty()
    val effectiveMode = if (!showCmsTab && mode == PluginWorkbenchMode.CMS) PluginWorkbenchMode.WORKBENCH else mode

    val listState = rememberLazyListState()
    val subDetailListState = rememberLazyListState()
    val bottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    val filteredInstalled = installed.filter { p ->
        val manifest = store.manifest(p.id)
        when (filter) {
            "enabled" -> if (!p.enabled) return@filter false
            "disabled" -> if (p.enabled) return@filter false
            "updatable" -> if (!updatesMap.containsKey(p.id)) return@filter false
            "login" -> if (manifest?.login != true) return@filter false
            "adult" -> if (!p.adult) return@filter false
        }
        val q = search.trim().lowercase()
        q.isEmpty() || "${p.name} ${p.id} ${typeLabel(p.type)} ${originLabel(p.origin)}".lowercase().contains(q)
    }

    Box(Modifier.fillMaxSize()) {
        SubPage(
            title = activeSub?.name?.ifEmpty { "订阅详情" } ?: "插件",
            onBack = { if (activeSub != null) selectedSubUrl = null else onBack() },
            pinned = {
                val st = if (activeSub != null) subDetailListState else listState
                st.firstVisibleItemIndex > 0 || st.firstVisibleItemScrollOffset > 4
            },
            trailing = {
                PluginsTopBarTrailing(
                    activeSub = activeSub,
                    busy = busy,
                    hasUpdates = updatesMap.isNotEmpty(),
                    enableCMS = ia.settings.enableCMS,
                    addMenuOpen = addMenuOpen,
                    onToggleAddMenu = { addMenuOpen = it },
                    onRefreshSub = { sub ->
                        if (!busy) run {
                            val updated = store.refreshSubscription(sub.url)
                            updated?.error?.let { throw PluginException("E_INSTALL", it) }
                            "已刷新「${updated?.name?.ifEmpty { sub.name } ?: sub.name}」"
                        }
                    },
                    onDeleteSub = { sub -> removing = "sub:${sub.url}" to sub.name.ifEmpty { sub.url } },
                    onRefreshAll = {
                        if (!busy) run {
                            store.refreshSubscriptions()
                            "已并发检查 ${store.subscriptions.size} 个订阅更新"
                        }
                    },
                    onOpenDialog = { dialog = it },
                    onPickFiles = { picker.launch(arrayOf("*/*")) },
                )
            },
        ) { top ->
            if (activeSub != null) {
                SubscriptionDetailContent(
                    sub = activeSub,
                    top = top,
                    bottomInset = bottomInset,
                    listState = subDetailListState,
                    adult = adult,
                    enableCMS = ia.settings.enableCMS,
                    busy = busy,
                    message = message,
                    error = error,
                    installedById = installedById,
                    subPresenceCount = subPresenceCount,
                    store = store,
                    cms = cms,
                    search = subDetailSearch,
                    onSearchChange = { subDetailSearch = it },
                    selectedType = subDetailType,
                    onTypeChange = { subDetailType = it },
                    selectedState = subDetailState,
                    onStateChange = { subDetailState = it },
                    runTask = ::run,
                    describePasted = ::describe,
                )
            } else {
                PluginsMainList(
                    top = top,
                    bottomInset = bottomInset,
                    listState = listState,
                    store = store,
                    cms = cms,
                    accounts = accounts,
                    scope = scope,
                    adult = adult,
                    enableCMS = ia.settings.enableCMS,
                    showCmsTab = showCmsTab,
                    effectiveMode = effectiveMode,
                    onModeChange = { m ->
                        mode = m
                        if (m != PluginWorkbenchMode.WORKBENCH) {
                            batchMode = false
                            selectedIds.clear()
                        }
                    },
                    installed = installed,
                    filteredInstalled = filteredInstalled,
                    hiddenAdultCount = hiddenAdultCount,
                    installedById = installedById,
                    updatesMap = updatesMap,
                    bundled = bundled,
                    visibleCms = visibleCms,
                    busy = busy,
                    message = message,
                    error = error,
                    search = search,
                    onSearchChange = { search = it },
                    filter = filter,
                    onFilterChange = { filter = it },
                    batchMode = batchMode,
                    onBatchModeChange = { on ->
                        batchMode = on
                        if (!on) selectedIds.clear()
                    },
                    selectedIds = selectedIds,
                    collapsedBuckets = collapsedBuckets,
                    autoCollapsedBuckets = autoCollapsedBuckets,
                    subListSearch = subListSearch,
                    onSubListSearchChange = { subListSearch = it },
                    subListFilter = subListFilter,
                    onSubListFilterChange = { subListFilter = it },
                    cmsSearch = cmsSearch,
                    onCmsSearchChange = { cmsSearch = it },
                    cmsFilter = cmsFilter,
                    onCmsFilterChange = { cmsFilter = it },
                    onOpenSubDetail = { s, updInSub ->
                        subDetailSearch = ""
                        subDetailType = "all"
                        subDetailState = if (updInSub > 0) "updatable" else "all"
                        selectedSubUrl = s.url
                    },
                    onOpenDialog = { dialog = it },
                    onOpenLogin = { loginPluginId = it },
                    onOpenLogs = { id, name -> viewingLogPlugin = id to name },
                    onOpenDomains = { id, name -> managingDomainsPlugin = id to name },
                    onRemove = { key, name -> removing = key to name },
                    report = ::report,
                    runTask = ::run,
                    describePasted = ::describe,
                )
            }
        }

        FloatingBatchBar(
            visible = batchMode && activeSub == null && effectiveMode == PluginWorkbenchMode.WORKBENCH,
            selectedIds = selectedIds,
            filteredIds = filteredInstalled.map { it.id },
            onBatchEnable = { on ->
                val n = store.setEnabledBatch(selectedIds.toSet(), on)
                selectedIds.clear()
                report(if (on) "已批量启用 $n 个插件" else "已批量停用 $n 个插件", null)
            },
            onRequestBatchDelete = { confirmBatchDelete = true },
            modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(horizontal = 14.dp, vertical = 14.dp),
        )

        AnimatedVisibility(
            busy,
            Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = if (batchMode) 76.dp else 18.dp),
            enter = Motion.riseEnter,
            exit = Motion.riseExit,
        ) {
            Row(
                Modifier.glassSurface(RoundedCornerShape(50), shadowRadius = 16.dp, fallbackAlpha = 2.2f).padding(horizontal = 18.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                GlassSpinner(size = 18.dp, stroke = 2.dp)
                Text(message ?: "正在处理…", color = c.text, fontSize = 14.sp)
            }
        }
    }

    when (dialog) {
        "url", "sub" -> InputDialog(
            if (dialog == "url") "从网址添加" else "添加订阅地址",
            if (dialog == "url") "插件 / manifest / 订阅列表的 https 链接" else "订阅列表 https 链接",
            onDismiss = { dialog = null },
        ) { text ->
            dialog = null; run { describe(store.interpret(text)) }
        }
        "paste" -> PasteDialog(onDismiss = { dialog = null }) { text -> dialog = null; run { describe(store.interpret(text, "paste")) } }
        "cms" -> CMSDialog(adultUnlocked = adult, onDismiss = { dialog = null }) { name, api, isAdult ->
            dialog = null; run { val s = cms.add(name, api, isAdult); "已添加「${s.name}」· ${s.categories.size} 个分类" }
        }
    }
    loginPluginId?.let { pid ->
        PluginLoginDialog(
            pluginId = pid,
            onDismiss = { loginPluginId = null },
            onLoggedIn = { name -> report("已登录：$name", null) },
        )
    }
    viewingLogPlugin?.let { (pid, pname) ->
        PluginLogDialog(
            pluginId = pid,
            pluginName = pname,
            store = store,
            onDismiss = { viewingLogPlugin = null },
            onToast = { msg -> report(msg, null) },
        )
    }
    managingDomainsPlugin?.let { (pid, pname) ->
        PluginDomainsDialog(
            pluginId = pid,
            pluginName = pname,
            store = store,
            onDismiss = { managingDomainsPlugin = null },
            onToast = { ok, err -> report(ok, err) },
        )
    }
    removing?.let { (key, name) ->
        GlassConfirm(
            onDismissRequest = { removing = null },
            title = "删除「$name」？",
            message = if (key.startsWith("sub:")) "只删除订阅，已安装的插件保留。" else "删除后可以重新添加。",
            confirmText = "删除",
            destructive = true,
            onConfirm = {
                val id = key.substringAfter(':')
                when {
                    key.startsWith("plugin:") -> store.remove(id)
                    key.startsWith("cms:") -> cms.remove(id)
                    else -> {
                        store.removeSubscription(id)
                        if (selectedSubUrl == id) selectedSubUrl = null
                    }
                }
                removing = null
                report("已删除「$name」", null)
            },
        )
    }
    if (confirmBatchDelete) {
        GlassConfirm(
            onDismissRequest = { confirmBatchDelete = false },
            title = "批量卸载 ${selectedIds.size} 个插件？",
            message = "卸载后将移除所选插件包及本地存储，可随时从订阅或本地文件重新安装。",
            confirmText = "批量卸载",
            destructive = true,
            onConfirm = {
                val n = store.removeBatch(selectedIds.toSet())
                selectedIds.clear()
                batchMode = false
                confirmBatchDelete = false
                report("已批量卸载 $n 个插件", null)
            },
        )
    }
}

@Composable
private fun PluginsTopBarTrailing(
    activeSub: PluginSubscription?,
    busy: Boolean,
    hasUpdates: Boolean,
    enableCMS: Boolean,
    addMenuOpen: Boolean,
    onToggleAddMenu: (Boolean) -> Unit,
    onRefreshSub: (PluginSubscription) -> Unit,
    onDeleteSub: (PluginSubscription) -> Unit,
    onRefreshAll: () -> Unit,
    onOpenDialog: (String) -> Unit,
    onPickFiles: () -> Unit,
) {
    val c = IdjThemeColors
    if (activeSub != null) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            PlainIconButton(Icons.Outlined.Refresh, "刷新此订阅", tint = c.text, iconSize = 20.dp) { onRefreshSub(activeSub) }
            PlainIconButton(Icons.Outlined.Delete, "删除订阅", tint = c.danger, iconSize = 20.dp) { onDeleteSub(activeSub) }
        }
    } else {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box {
                PlainIconButton(Icons.Outlined.Sync, "检查更新", tint = if (hasUpdates) c.accentWarm else c.text, iconSize = 20.dp) {
                    if (!busy) onRefreshAll()
                }
                if (hasUpdates) {
                    Box(Modifier.align(Alignment.TopEnd).padding(top = 6.dp, end = 6.dp).size(7.dp).clip(CircleShape).background(c.accentWarm))
                }
            }
            Box {
                PlainIconButton(Icons.Outlined.Add, "添加插件或订阅", tint = c.accent, iconSize = 22.dp) { onToggleAddMenu(true) }
                GlassMenu(addMenuOpen, { onToggleAddMenu(false) }) {
                    GlassMenuItem("从网址添加", icon = ProfileIcons.link) { onToggleAddMenu(false); onOpenDialog("url") }
                    GlassMenuItem("从文件导入（支持多选）", icon = ProfileIcons.file) { onToggleAddMenu(false); onPickFiles() }
                    GlassMenuItem("粘贴插件 / M3U / TVBox", icon = ProfileIcons.paste) { onToggleAddMenu(false); onOpenDialog("paste") }
                    GlassMenuDivider()
                    GlassMenuItem("添加订阅地址", icon = Icons.Outlined.RssFeed) { onToggleAddMenu(false); onOpenDialog("sub") }
                    if (enableCMS) {
                        GlassMenuItem("添加采集站（苹果 CMS）", icon = ProfileIcons.server) { onToggleAddMenu(false); onOpenDialog("cms") }
                    }
                }
            }
        }
    }
}

@Composable
private fun PluginsMainList(
    top: Dp,
    bottomInset: Dp,
    listState: LazyListState,
    store: PluginStore,
    cms: CMSStore,
    accounts: PluginAccountManager,
    scope: CoroutineScope,
    adult: Boolean,
    enableCMS: Boolean,
    showCmsTab: Boolean,
    effectiveMode: PluginWorkbenchMode,
    onModeChange: (PluginWorkbenchMode) -> Unit,
    installed: List<PluginStore.Installed>,
    filteredInstalled: List<PluginStore.Installed>,
    hiddenAdultCount: Int,
    installedById: Map<String, PluginStore.Installed>,
    updatesMap: Map<String, Pair<String, PluginSubscription.Entry>>,
    bundled: List<Pair<String, PluginManifest>>,
    visibleCms: List<CMSSite>,
    busy: Boolean,
    message: String?,
    error: Boolean,
    search: String,
    onSearchChange: (String) -> Unit,
    filter: String,
    onFilterChange: (String) -> Unit,
    batchMode: Boolean,
    onBatchModeChange: (Boolean) -> Unit,
    selectedIds: MutableList<String>,
    collapsedBuckets: MutableList<String>,
    autoCollapsedBuckets: MutableList<String>,
    subListSearch: String,
    onSubListSearchChange: (String) -> Unit,
    subListFilter: String,
    onSubListFilterChange: (String) -> Unit,
    cmsSearch: String,
    onCmsSearchChange: (String) -> Unit,
    cmsFilter: String,
    onCmsFilterChange: (String) -> Unit,
    onOpenSubDetail: (PluginSubscription, Int) -> Unit,
    onOpenDialog: (String) -> Unit,
    onOpenLogin: (String) -> Unit,
    onOpenLogs: (String, String) -> Unit,
    onOpenDomains: (String, String) -> Unit,
    onRemove: (String, String) -> Unit,
    report: (String?, String?) -> Unit,
    runTask: (suspend () -> String) -> Unit,
    describePasted: suspend (PluginStore.Pasted) -> String,
) {
    val c = IdjThemeColors
    val enabledCount = installed.count { it.enabled }
    val updatableCount = updatesMap.size
    val failedSubCount = store.subscriptions.count { !it.error.isNullOrBlank() }

    val grouped = filteredInstalled.groupBy { bucketKeyFor(it.type) }
    val activeBuckets = BUCKET_ORDER.filter { !grouped[it].isNullOrEmpty() }
    val forceExpand = search.trim().isNotEmpty() || filter != "all"

    LaunchedEffect(activeBuckets, installed.size) {
        for (bk in activeBuckets) {
            if ((grouped[bk]?.size ?: 0) > 8 && bk !in autoCollapsedBuckets) {
                autoCollapsedBuckets.add(bk)
                if (bk !in collapsedBuckets) collapsedBuckets.add(bk)
            }
        }
    }

    LazyColumn(
        Modifier.fillMaxSize().imePadding(),
        state = listState,
        contentPadding = PaddingValues(
            start = 16.dp,
            end = 16.dp,
            top = top + 10.dp,
            bottom = bottomInset + if (batchMode && effectiveMode == PluginWorkbenchMode.WORKBENCH) 96.dp else 44.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(0.dp),
    ) {
        item("health_strip") {
            HealthOverviewRow(
                enabledCount = enabledCount,
                totalCount = installed.size,
                updatableCount = updatableCount,
                subCount = store.subscriptions.size,
                failedSubCount = failedSubCount,
                effectiveMode = effectiveMode,
                filter = filter,
                onTapEnabled = {
                    onModeChange(PluginWorkbenchMode.WORKBENCH)
                    onFilterChange(if (filter == "enabled") "all" else "enabled")
                },
                onTapUpdatable = {
                    onModeChange(PluginWorkbenchMode.WORKBENCH)
                    onFilterChange(if (filter == "updatable") "all" else "updatable")
                },
                onTapSubs = {
                    onModeChange(PluginWorkbenchMode.SUBS)
                    if (failedSubCount > 0) onSubListFilterChange("failed")
                },
            )
        }

        item("mode_bar") {
            ModeSwitcherRow(
                effectiveMode = effectiveMode,
                showCmsTab = showCmsTab,
                installedCount = installed.size,
                subCount = store.subscriptions.size,
                cmsCount = visibleCms.size,
                batchMode = batchMode,
                onModeChange = onModeChange,
                onBatchModeChange = onBatchModeChange,
            )
        }

        if (message != null) {
            item("msg_note") { Box(Modifier.padding(bottom = 10.dp)) { Note(message, error) } }
        }

        when (effectiveMode) {
            PluginWorkbenchMode.WORKBENCH -> channelWorkbenchItems(
                c = c,
                store = store,
                accounts = accounts,
                scope = scope,
                adult = adult,
                installed = installed,
                grouped = grouped,
                activeBuckets = activeBuckets,
                forceExpand = forceExpand,
                hiddenAdultCount = hiddenAdultCount,
                updatesMap = updatesMap,
                bundled = bundled,
                busy = busy,
                search = search,
                onSearchChange = onSearchChange,
                filter = filter,
                onFilterChange = onFilterChange,
                batchMode = batchMode,
                selectedIds = selectedIds,
                collapsedBuckets = collapsedBuckets,
                onOpenDialog = onOpenDialog,
                onOpenLogin = onOpenLogin,
                onOpenLogs = onOpenLogs,
                onOpenDomains = onOpenDomains,
                onRemove = onRemove,
                report = report,
                runTask = runTask,
                describePasted = describePasted,
            )
            PluginWorkbenchMode.SUBS -> subscriptionListItems(
                c = c,
                store = store,
                adult = adult,
                enableCMS = enableCMS,
                installedById = installedById,
                busy = busy,
                failedSubCount = failedSubCount,
                subListSearch = subListSearch,
                onSubListSearchChange = onSubListSearchChange,
                subListFilter = subListFilter,
                onSubListFilterChange = onSubListFilterChange,
                onOpenSubDetail = onOpenSubDetail,
                onOpenDialog = onOpenDialog,
                report = report,
                runTask = runTask,
            )
            PluginWorkbenchMode.CMS -> macCmsListItems(
                cms = cms,
                visibleCms = visibleCms,
                cmsSearch = cmsSearch,
                onCmsSearchChange = onCmsSearchChange,
                cmsFilter = cmsFilter,
                onCmsFilterChange = onCmsFilterChange,
                onOpenDialog = onOpenDialog,
                onRemove = onRemove,
            )
        }
    }
}

private fun LazyListScope.channelWorkbenchItems(
    c: IdjColors,
    store: PluginStore,
    accounts: PluginAccountManager,
    scope: CoroutineScope,
    adult: Boolean,
    installed: List<PluginStore.Installed>,
    grouped: Map<String, List<PluginStore.Installed>>,
    activeBuckets: List<String>,
    forceExpand: Boolean,
    hiddenAdultCount: Int,
    updatesMap: Map<String, Pair<String, PluginSubscription.Entry>>,
    bundled: List<Pair<String, PluginManifest>>,
    busy: Boolean,
    search: String,
    onSearchChange: (String) -> Unit,
    filter: String,
    onFilterChange: (String) -> Unit,
    batchMode: Boolean,
    selectedIds: MutableList<String>,
    collapsedBuckets: MutableList<String>,
    onOpenDialog: (String) -> Unit,
    onOpenLogin: (String) -> Unit,
    onOpenLogs: (String, String) -> Unit,
    onOpenDomains: (String, String) -> Unit,
    onRemove: (String, String) -> Unit,
    report: (String?, String?) -> Unit,
    runTask: (suspend () -> String) -> Unit,
    describePasted: suspend (PluginStore.Pasted) -> String,
) {
    item("wb_search_chips") {
        val disabledCount = installed.count { !it.enabled }
        val loginCount = installed.count { store.manifest(it.id)?.login == true }
        val adultCount = installed.count { it.adult }
        val anyCollapsed = activeBuckets.any { it in collapsedBuckets }
        WorkbenchSearchBar(
            search = search,
            onSearchChange = onSearchChange,
            filter = filter,
            onFilterChange = onFilterChange,
            totalCount = installed.size,
            disabledCount = disabledCount,
            updatableCount = updatesMap.size,
            loginCount = loginCount,
            adultCount = adultCount,
            showFoldToggle = activeBuckets.isNotEmpty() && !forceExpand,
            anyCollapsed = anyCollapsed,
            onToggleFoldAll = {
                if (anyCollapsed) collapsedBuckets.clear()
                else { collapsedBuckets.clear(); collapsedBuckets.addAll(activeBuckets) }
            },
        )
    }

    if (installed.isEmpty()) {
        item("wb_empty_zero") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.Extension,
                title = "还没有安装任何插件",
                sub = "点击右上角「+」从网址、本地文件、剪贴板或订阅源导入 .idjplugin 插件包。",
                actionLabel = "从网址或订阅添加",
            ) { onOpenDialog("url") }
        }
    } else if (activeBuckets.isEmpty()) {
        item("wb_empty_filter") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.FilterAltOff,
                title = "没有匹配的插件",
                sub = "请更换搜索关键词或清除状态筛选。",
                actionLabel = "重置筛选",
            ) { onSearchChange(""); onFilterChange("all") }
        }
    } else {
        activeBuckets.forEach { bk ->
            val bucketList = grouped[bk].orEmpty()
            val isCollapsed = !forceExpand && (bk in collapsedBuckets)
            val st = bucketStyle(c, bk)
            val bucketEnabled = bucketList.count { it.enabled }
            val allEnabled = bucketEnabled == bucketList.size
            val bucketUpdates = bucketList.count { updatesMap.containsKey(it.id) }
            val bucketIds = bucketList.map { it.id }.toSet()
            val allSelectedInBucket = bucketIds.isNotEmpty() && bucketIds.all { it in selectedIds }

            item(key = "hdr_$bk", contentType = "bucket_header") {
                BucketHeaderRow(
                    style = st,
                    enabledCount = bucketEnabled,
                    totalCount = bucketList.size,
                    updatesCount = bucketUpdates,
                    collapsed = isCollapsed,
                    batchMode = batchMode,
                    allSelectedInBucket = allSelectedInBucket,
                    allEnabled = allEnabled,
                    onToggleCollapse = {
                        if (!forceExpand) {
                            if (isCollapsed) collapsedBuckets.remove(bk) else collapsedBuckets.add(bk)
                        }
                    },
                    onToggleBucketSelect = {
                        if (allSelectedInBucket) selectedIds.removeAll(bucketIds)
                        else bucketIds.forEach { if (it !in selectedIds) selectedIds.add(it) }
                    },
                    onToggleBucketEnabled = { store.setEnabledBatch(bucketIds, !allEnabled) },
                )
            }

            if (!isCollapsed) {
                itemsIndexed(bucketList, key = { _, p -> "pl_${p.id}" }, contentType = { _, _ -> "plugin_row" }) { idx, p ->
                    val isLast = idx == bucketList.lastIndex
                    val rowShape = if (isLast) RoundedCornerShape(bottomStart = 16.dp, bottomEnd = 16.dp) else RoundedCornerShape(0.dp)
                    val manifest = remember(p.id, p.version) { store.manifest(p.id) }
                    val allowsLogin = manifest?.login == true
                    val prof = accounts.profile(p.id)
                    val syncNote = accounts.lastSyncNote[p.id]
                    val updatePair = updatesMap[p.id]
                    val selected = p.id in selectedIds
                    val accountPart = when {
                        !allowsLogin -> null
                        prof != null -> "已登录：${prof.nickname}" + (syncNote?.let { " · $it" } ?: "")
                        else -> "支持账号登录"
                    }
                    val subText = listOfNotNull(
                        "v${p.version} · ${originLabel(p.origin)} · ${if (p.enabled) "已启用" else "已停用"}",
                        updatePair?.second?.version?.let { "可更新至 v$it" },
                        accountPart,
                    ).joinToString("\n")

                    Column(
                        Modifier.fillMaxWidth()
                            .padding(bottom = if (isLast) 6.dp else 0.dp)
                            .clip(rowShape)
                            .background(if (selected) c.accentSoft else c.card)
                            .border(0.8.dp, c.cardBorder, rowShape)
                            .then(
                                if (batchMode) Modifier.clickable {
                                    if (selected) selectedIds.remove(p.id) else selectedIds.add(p.id)
                                } else Modifier,
                            ),
                    ) {
                        if (idx > 0) Hairline(Modifier.padding(start = 46.dp))
                        WorkbenchPluginRow(
                            title = p.name,
                            tags = listOfNotNull(
                                if (updatePair != null) "可更新" else null,
                                if (prof != null) "已登录" else null,
                                if (p.extraDomains.isNotEmpty()) "授权域 +${p.extraDomains.size}" else null,
                                if (p.adult) "18+" else null,
                            ),
                            sub = subText,
                            on = p.enabled,
                            hasUpdate = updatePair != null,
                            batchMode = batchMode,
                            selected = selected,
                            onToggle = { store.setEnabled(p.id, it) },
                            extraActions = buildList {
                                if (updatePair != null) {
                                    val (subUrl, entry) = updatePair
                                    add("更新到 v${entry.version}" to {
                                        if (!busy) runTask { describePasted(store.interpret(entry.manifest, "订阅：$subUrl")) }
                                    })
                                }
                                if (allowsLogin) {
                                    if (prof == null) {
                                        add("登录账号" to { onOpenLogin(p.id) })
                                    } else {
                                        add("立即同步" to {
                                            scope.launch {
                                                accounts.syncAccount(p.id, force = true)
                                                report(accounts.lastSyncNote[p.id] ?: "同步完成", null)
                                            }
                                        })
                                        add("退出账号" to {
                                            scope.launch {
                                                accounts.logout(p.id)
                                                report("已退出「${p.name}」账号", null)
                                            }
                                        })
                                    }
                                }
                                val domLabel = if (p.extraDomains.isNotEmpty()) "域名权限（+${p.extraDomains.size}）" else "域名权限"
                                add(domLabel to { onOpenDomains(p.id, p.name) })
                                add("查看运行日志" to { onOpenLogs(p.id, p.name) })
                                add("清除 Cookie 与存储" to {
                                    store.clearData(p.id)
                                    report("已清除「${p.name}」的数据", null)
                                })
                            },
                            onRemove = { onRemove("plugin:${p.id}", p.name) },
                        )
                    }
                }
            } else {
                item(key = "sp_$bk") { Spacer(Modifier.height(6.dp)) }
            }
        }
    }

    if (hiddenAdultCount > 0) {
        item("hidden_adult_note") {
            Text(
                "另有 $hiddenAdultCount 个 18+ 插件已隐藏：在「片源管理」解锁后显示。",
                color = c.secondary,
                fontSize = 12.sp,
                modifier = Modifier.padding(horizontal = 4.dp, vertical = 8.dp),
            )
        }
    }

    if (bundled.isNotEmpty()) {
        val visibleBundled = bundled.filter { !it.second.adult || adult }
        val missingBundled = visibleBundled.filter { (_, m) -> store.plugins.none { it.id == m.id } }
        item("bundled_hdr") {
            Spacer(Modifier.height(10.dp))
            Group(
                "推荐插件（App 内置）",
                footer = if (visibleBundled.isEmpty()) "App 内置了 ${bundled.size} 个成人视频与漫画插件，在「片源管理」打开成人内容后显示。" else null,
            ) {
                if (missingBundled.size > 1) {
                    LinkRow("一键安装全部推荐（${missingBundled.size}）", ProfileIcons.add) {
                        if (!busy) runTask {
                            var ok = 0
                            for ((file, _) in missingBundled) runCatching { store.install(store.bundledText(file), "内置") }.onSuccess { ok++ }
                            "已安装 $ok 个推荐插件"
                        }
                    }
                    RowDivider()
                }
                visibleBundled.forEachIndexed { i, (file, m) ->
                    if (i > 0) Hairline(Modifier.padding(start = 14.dp))
                    val inst = store.plugins.firstOrNull { it.id == m.id }
                    val newer = inst != null && PluginManifest.compare(m.version, inst.version) > 0
                    EntryRow(
                        m.name,
                        listOfNotNull(m.type?.label, if (m.adult) "18+" else null),
                        when { inst == null -> "安装"; newer -> "更新"; else -> null },
                        sub = m.description,
                        padded = true,
                    ) {
                        runTask { val r = store.install(store.bundledText(file), "内置"); "已安装「${r.name}」${r.version}" }
                    }
                }
            }
        }
    }

    item("sandbox_footer") {
        Text(
            "插件运行在 QuickJS 沙箱中，仅能访问 manifest 声明的域名；未成年相关内容一律过滤。",
            color = c.tertiary,
            fontSize = 11.5.sp,
            lineHeight = 16.sp,
            modifier = Modifier.padding(horizontal = 4.dp, vertical = 10.dp),
        )
    }
}

private fun LazyListScope.subscriptionListItems(
    c: IdjColors,
    store: PluginStore,
    adult: Boolean,
    enableCMS: Boolean,
    installedById: Map<String, PluginStore.Installed>,
    busy: Boolean,
    failedSubCount: Int,
    subListSearch: String,
    onSubListSearchChange: (String) -> Unit,
    subListFilter: String,
    onSubListFilterChange: (String) -> Unit,
    onOpenSubDetail: (PluginSubscription, Int) -> Unit,
    onOpenDialog: (String) -> Unit,
    report: (String?, String?) -> Unit,
    runTask: (suspend () -> String) -> Unit,
) {
    val subQ = subListSearch.trim().lowercase()
    val filteredSubs = store.subscriptions.filter { s ->
        val hasUpdate = s.plugins.any { e ->
            (e.adult != true || adult) &&
                installedById[e.id]?.let { inst -> e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0 } == true
        }
        when (subListFilter) {
            "updates" -> if (!hasUpdate) return@filter false
            "failed" -> if (s.error.isNullOrBlank()) return@filter false
        }
        subQ.isEmpty() || "${s.name} ${s.url}".lowercase().contains(subQ)
    }
    val subsWithUpdates = store.subscriptions.count { s ->
        s.plugins.any { e ->
            (e.adult != true || adult) &&
                installedById[e.id]?.let { inst -> e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0 } == true
        }
    }

    item("sub_l1_controls") {
        Column(Modifier.padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            GlassSearchField(subListSearch, onSubListSearchChange, placeholder = "搜索订阅名称或链接", minHeight = 40.dp)
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                WorkbenchChip("全部 ${store.subscriptions.size}", subListFilter == "all") { onSubListFilterChange("all") }
                if (subsWithUpdates > 0) WorkbenchChip("有更新 $subsWithUpdates", subListFilter == "updates", tint = c.accentWarm) { onSubListFilterChange("updates") }
                if (failedSubCount > 0) WorkbenchChip("失败 $failedSubCount", subListFilter == "failed", tint = c.danger) { onSubListFilterChange("failed") }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("添加订阅", Modifier.weight(1f), icon = Icons.Outlined.Add, small = true, height = 34.dp) { onOpenDialog("sub") }
                if (store.subscriptions.isNotEmpty()) {
                    PillButton(
                        if (busy) "刷新中…" else "刷新全部",
                        Modifier.weight(1f),
                        icon = Icons.Outlined.Sync,
                        tone = PillTone.Ink,
                        small = true,
                        height = 34.dp,
                        enabled = !busy,
                    ) {
                        runTask { store.refreshSubscriptions(); "已并发刷新 ${store.subscriptions.size} 个订阅" }
                    }
                }
                if (failedSubCount > 0) {
                    Box(
                        Modifier.height(34.dp).clip(CircleShape).background(c.dangerSoft)
                            .clickable { report("已清理 ${store.removeFailedSubscriptions()} 个失效订阅", null) }
                            .padding(horizontal = 12.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("清失效", color = c.danger, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }

    if (store.subscriptions.isEmpty()) {
        item("sub_empty_zero") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.RssFeed,
                title = "还没有添加任何订阅源",
                sub = "添加 subscription.json 链接后，可按分类搜索并按需挑装，不再铺满整页。",
                actionLabel = "添加订阅地址",
            ) { onOpenDialog("sub") }
        }
    } else if (filteredSubs.isEmpty()) {
        item("sub_empty_filter") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.SearchOff,
                title = "没有匹配的订阅源",
                sub = "尝试更换关键词或切换状态筛选。",
                actionLabel = "重置筛选",
            ) { onSubListSearchChange(""); onSubListFilterChange("all") }
        }
    } else {
        items(filteredSubs, key = { "sub_card_${it.url}" }, contentType = { "sub_card" }) { s ->
            val visEntries = s.plugins.filter { it.adult != true || adult }
            val instInSub = visEntries.count { installedById.containsKey(it.id) }
            val updInSub = visEntries.count { e ->
                installedById[e.id]?.let { inst -> e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0 } == true
            }
            SubscriptionSummaryCard(
                sub = s,
                visibleCount = visEntries.size,
                installedCount = instInSub,
                updatableCount = updInSub,
                showCmsCount = enableCMS && s.cms.isNotEmpty(),
                onClick = { onOpenSubDetail(s, updInSub) },
            )
        }
    }
}

private fun LazyListScope.macCmsListItems(
    cms: CMSStore,
    visibleCms: List<CMSSite>,
    cmsSearch: String,
    onCmsSearchChange: (String) -> Unit,
    cmsFilter: String,
    onCmsFilterChange: (String) -> Unit,
    onOpenDialog: (String) -> Unit,
    onRemove: (String, String) -> Unit,
) {
    val cq = cmsSearch.trim().lowercase()
    val filteredCms = visibleCms.filter { s ->
        when (cmsFilter) {
            "enabled" -> if (!s.enabled) return@filter false
            "disabled" -> if (s.enabled) return@filter false
            "adult" -> if (!s.adult) return@filter false
        }
        cq.isEmpty() || "${s.name} ${s.api}".lowercase().contains(cq)
    }

    item("cms_controls") {
        val c = IdjThemeColors
        Column(Modifier.padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            GlassSearchField(cmsSearch, onCmsSearchChange, placeholder = "搜索采集站名称或接口地址", minHeight = 40.dp)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    WorkbenchChip("全部 ${visibleCms.size}", cmsFilter == "all") { onCmsFilterChange("all") }
                    WorkbenchChip("已启用", cmsFilter == "enabled", tint = c.ok) { onCmsFilterChange("enabled") }
                    WorkbenchChip("已停用", cmsFilter == "disabled") { onCmsFilterChange("disabled") }
                    if (visibleCms.any { it.adult }) WorkbenchChip("18+", cmsFilter == "adult", tint = c.danger) { onCmsFilterChange("adult") }
                }
                PillButton("添加", icon = Icons.Outlined.Add, small = true, height = 32.dp) { onOpenDialog("cms") }
            }
        }
    }

    if (visibleCms.isEmpty()) {
        item("cms_empty_zero") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.Dns,
                title = "暂未添加苹果 CMS 采集站",
                sub = "采集站使用内置苹果 CMS v10 适配器（?ac=list / ?ac=detail），仅支持 HTTPS 直链播放。",
                actionLabel = "添加采集站",
            ) { onOpenDialog("cms") }
        }
    } else if (filteredCms.isEmpty()) {
        item("cms_empty_filter") {
            EmptyWorkbenchCard(
                icon = Icons.Outlined.FilterAltOff,
                title = "没有匹配的采集站",
                sub = "请更换搜索关键词或重置筛选。",
                actionLabel = "重置筛选",
            ) { onCmsSearchChange(""); onCmsFilterChange("all") }
        }
    } else {
        items(filteredCms, key = { "cms_${it.key}" }, contentType = { "cms_row" }) { s ->
            Box(Modifier.fillMaxWidth().padding(bottom = 8.dp).dsCard(16.dp)) {
                SourceRow(
                    ProfileIcons.server,
                    s.name,
                    if (s.adult) listOf("18+") else emptyList(),
                    "${runCatching { java.net.URI(s.api).host }.getOrNull() ?: ""} · ${s.categories.size} 个分类",
                    s.enabled,
                    onToggle = { cms.setEnabled(s.key, it) },
                ) { onRemove("cms:${s.key}", s.name) }
            }
        }
    }
}

@Composable
private fun SubscriptionDetailContent(
    sub: PluginSubscription,
    top: Dp,
    bottomInset: Dp,
    listState: LazyListState,
    adult: Boolean,
    enableCMS: Boolean,
    busy: Boolean,
    message: String?,
    error: Boolean,
    installedById: Map<String, PluginStore.Installed>,
    subPresenceCount: Map<String, Int>,
    store: PluginStore,
    cms: CMSStore,
    search: String,
    onSearchChange: (String) -> Unit,
    selectedType: String,
    onTypeChange: (String) -> Unit,
    selectedState: String,
    onStateChange: (String) -> Unit,
    runTask: (suspend () -> String) -> Unit,
    describePasted: suspend (PluginStore.Pasted) -> String,
) {
    val c = IdjThemeColors
    val subVisiblePlugins = sub.plugins.filter { it.adult != true || adult }
    val subTypes = remember(subVisiblePlugins) {
        subVisiblePlugins.map { bucketKeyFor(it.type ?: "other") }.distinct()
            .sortedBy { BUCKET_ORDER.indexOf(it).let { idx -> if (idx < 0) 99 else idx } }
    }
    val q = search.trim().lowercase()
    val filteredEntries = subVisiblePlugins.filter { e ->
        if (selectedType != "all" && bucketKeyFor(e.type ?: "other") != selectedType) return@filter false
        val inst = installedById[e.id]
        val newer = inst != null && e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0
        when (selectedState) {
            "missing" -> if (inst != null) return@filter false
            "updatable" -> if (!newer) return@filter false
            "installed" -> if (inst == null) return@filter false
        }
        q.isEmpty() || "${e.name} ${e.id} ${e.description.orEmpty()} ${typeLabel(e.type.orEmpty())}".lowercase().contains(q)
    }
    val actionableFiltered = filteredEntries.filter { e ->
        val inst = installedById[e.id]
        inst == null || (e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0)
    }
    val subInstalledCount = subVisiblePlugins.count { installedById.containsKey(it.id) }
    val subUpdatableCount = subVisiblePlugins.count { e ->
        val inst = installedById[e.id]
        inst != null && e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0
    }
    val subVisibleCms = if (enableCMS) sub.cms.filter { it.adult != true || adult } else emptyList()

    LazyColumn(
        Modifier.fillMaxSize().imePadding(),
        state = listState,
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = top + 10.dp, bottom = bottomInset + 56.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item("sub_header") {
            Column(Modifier.fillMaxWidth().dsCard(18.dp).padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(sub.url, color = c.secondary, fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, maxLines = 2, overflow = TextOverflow.Ellipsis)
                sub.error?.takeIf { it.isNotBlank() }?.let { errText ->
                    Text("同步失败：$errText", color = c.danger, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    MiniBadge("${subVisiblePlugins.size} 插件", c.accent, c.accentSoft)
                    MiniBadge("已装 $subInstalledCount", c.ok, c.okSoft)
                    if (subUpdatableCount > 0) MiniBadge("可更新 $subUpdatableCount", c.accentWarm, c.warmSoft)
                    if (subVisibleCms.isNotEmpty()) MiniBadge("${subVisibleCms.size} 采集站", c.secondary, c.glass)
                }
                if (actionableFiltered.isNotEmpty()) {
                    PillButton(
                        title = "安装 / 更新当前筛选（${actionableFiltered.size}）",
                        modifier = Modifier.fillMaxWidth(),
                        icon = Icons.Outlined.Download,
                        small = true,
                        height = 36.dp,
                        enabled = !busy,
                    ) {
                        runTask {
                            var ok = 0; var failed = 0
                            for (e in actionableFiltered) {
                                runCatching { store.interpret(e.manifest, "订阅：" + sub.url) }
                                    .onSuccess { ok++ }.onFailure { failed++ }
                            }
                            "已完成 $ok 个插件安装/更新" + if (failed > 0) "，失败 $failed 个" else ""
                        }
                    }
                }
            }
        }

        item("sub_search_filters") {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                GlassSearchField(search, onSearchChange, placeholder = "在订阅内搜索插件名、ID 或简介", minHeight = 40.dp)
                if (subTypes.size > 1) {
                    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        WorkbenchChip("全部分类", selectedType == "all") { onTypeChange("all") }
                        subTypes.forEach { tk ->
                            val st = bucketStyle(c, tk)
                            WorkbenchChip(st.label, selectedType == tk, tint = st.tint) { onTypeChange(tk) }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    WorkbenchChip("全部 ${subVisiblePlugins.size}", selectedState == "all") { onStateChange("all") }
                    WorkbenchChip("未安装 ${subVisiblePlugins.size - subInstalledCount}", selectedState == "missing") { onStateChange("missing") }
                    if (subUpdatableCount > 0) WorkbenchChip("可更新 $subUpdatableCount", selectedState == "updatable", tint = c.accentWarm) { onStateChange("updatable") }
                    WorkbenchChip("已安装 $subInstalledCount", selectedState == "installed", tint = c.ok) { onStateChange("installed") }
                }
            }
        }

        if (message != null) item("sub_msg") { Note(message, error) }

        if (filteredEntries.isEmpty()) {
            item("sub_empty") {
                EmptyWorkbenchCard(
                    icon = Icons.Outlined.FilterAltOff,
                    title = "当前筛选下没有插件",
                    sub = "可切换分类或清空搜索词查看更多插件。",
                    actionLabel = "重置筛选",
                ) { onSearchChange(""); onTypeChange("all"); onStateChange("all") }
            }
        } else {
            items(filteredEntries, key = { "sube_${it.id}_${it.manifest}" }) { e ->
                val inst = installedById[e.id]
                val newer = inst != null && e.version != null && PluginManifest.compare(e.version!!, inst.version) > 0
                val dupCount = subPresenceCount[e.id] ?: 1
                val verLine = when {
                    inst != null && newer -> "v${inst.version} → v${e.version}"
                    e.version != null -> "v${e.version}"
                    else -> null
                }
                val subLine = listOfNotNull(
                    verLine,
                    if (dupCount > 1) "同时存在于 $dupCount 个订阅" else null,
                    e.description?.takeIf { it.isNotBlank() },
                ).joinToString(" · ")
                Box(Modifier.fillMaxWidth().dsCard(15.dp)) {
                    EntryRow(
                        title = e.name,
                        tags = listOfNotNull(
                            e.type?.takeIf { it.isNotBlank() }?.let(::typeLabel),
                            if (e.adult == true) "18+" else null,
                            if (newer) "可更新" else null,
                        ),
                        action = when { inst == null -> "安装"; newer -> "更新"; else -> null },
                        sub = subLine,
                        padded = true,
                    ) {
                        if (!busy) runTask { describePasted(store.interpret(e.manifest, "订阅：" + sub.url)) }
                    }
                }
            }
        }

        if (subVisibleCms.isNotEmpty()) {
            item("sub_cms_hdr") {
                Text("附带采集站（${subVisibleCms.size}）", color = c.secondary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp, top = 4.dp))
            }
            val uniqueSubCms = subVisibleCms.distinctBy { it.api }
            items(uniqueSubCms, key = { "subc_${it.api}" }) { e ->
                val added = cms.sites.any { st -> runCatching { app.iduanju.core.cms.MacCMS.normalize(e.api) == st.api }.getOrDefault(false) }
                Box(Modifier.fillMaxWidth().dsCard(15.dp)) {
                    EntryRow(
                        title = e.name,
                        tags = listOfNotNull("MacCMS", if (e.adult == true) "18+" else null),
                        action = if (added) null else "添加",
                        sub = e.api,
                        padded = true,
                    ) {
                        if (!busy) runTask { val st = cms.add(e.name, e.api, e.adult ?: false, "订阅：" + sub.url); "已添加采集站 ${st.name}" }
                    }
                }
            }
        }
    }
}

@Composable
private fun HealthOverviewRow(
    enabledCount: Int,
    totalCount: Int,
    updatableCount: Int,
    subCount: Int,
    failedSubCount: Int,
    effectiveMode: PluginWorkbenchMode,
    filter: String,
    onTapEnabled: () -> Unit,
    onTapUpdatable: () -> Unit,
    onTapSubs: () -> Unit,
) {
    val c = IdjThemeColors
    Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        HealthStatCard(
            modifier = Modifier.weight(1f),
            label = "已启用",
            value = "$enabledCount",
            suffix = "/$totalCount",
            dotColor = if (enabledCount > 0) c.ok else c.tertiary,
            active = effectiveMode == PluginWorkbenchMode.WORKBENCH && filter == "enabled",
            onClick = onTapEnabled,
        )
        HealthStatCard(
            modifier = Modifier.weight(1f),
            label = "可更新",
            value = "$updatableCount",
            suffix = "",
            dotColor = if (updatableCount > 0) c.accentWarm else c.ok,
            valueColor = if (updatableCount > 0) c.accentWarm else c.text,
            active = effectiveMode == PluginWorkbenchMode.WORKBENCH && filter == "updatable",
            onClick = onTapUpdatable,
        )
        HealthStatCard(
            modifier = Modifier.weight(1f),
            label = if (failedSubCount > 0) "订阅异常" else "订阅源",
            value = if (failedSubCount > 0) "$failedSubCount" else "$subCount",
            suffix = if (failedSubCount > 0) "/$subCount" else "",
            dotColor = if (failedSubCount > 0) c.danger else if (subCount > 0) c.accent else c.tertiary,
            valueColor = if (failedSubCount > 0) c.danger else c.text,
            active = effectiveMode == PluginWorkbenchMode.SUBS,
            onClick = onTapSubs,
        )
    }
}

@Composable
private fun ModeSwitcherRow(
    effectiveMode: PluginWorkbenchMode,
    showCmsTab: Boolean,
    installedCount: Int,
    subCount: Int,
    cmsCount: Int,
    batchMode: Boolean,
    onModeChange: (PluginWorkbenchMode) -> Unit,
    onBatchModeChange: (Boolean) -> Unit,
) {
    val c = IdjThemeColors
    Row(
        Modifier.fillMaxWidth().padding(bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.weight(1f)
                .clip(RoundedCornerShape(13.dp))
                .background(c.card)
                .border(0.8.dp, c.cardBorder, RoundedCornerShape(13.dp))
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            val modes = buildList {
                add(PluginWorkbenchMode.WORKBENCH to installedCount)
                add(PluginWorkbenchMode.SUBS to subCount)
                if (showCmsTab) add(PluginWorkbenchMode.CMS to cmsCount)
            }
            modes.forEach { (m, count) ->
                val on = effectiveMode == m
                Box(
                    Modifier.weight(1f)
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (on) c.accent else Color.Transparent)
                        .clickable { onModeChange(m) }
                        .padding(vertical = 7.dp, horizontal = 4.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        "${m.label} $count",
                        color = if (on) c.onAccent else c.secondary,
                        fontSize = 12.sp,
                        fontWeight = if (on) FontWeight.Bold else FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        if (effectiveMode == PluginWorkbenchMode.WORKBENCH && installedCount > 0) {
            Box(
                Modifier.clip(RoundedCornerShape(12.dp))
                    .background(if (batchMode) c.accentSoft else c.card)
                    .border(0.8.dp, if (batchMode) c.accentLine else c.cardBorder, RoundedCornerShape(12.dp))
                    .clickable { onBatchModeChange(!batchMode) }
                    .padding(horizontal = 11.dp, vertical = 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(if (batchMode) "完成" else "批量", color = if (batchMode) c.accent else c.text, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun WorkbenchSearchBar(
    search: String,
    onSearchChange: (String) -> Unit,
    filter: String,
    onFilterChange: (String) -> Unit,
    totalCount: Int,
    disabledCount: Int,
    updatableCount: Int,
    loginCount: Int,
    adultCount: Int,
    showFoldToggle: Boolean,
    anyCollapsed: Boolean,
    onToggleFoldAll: () -> Unit,
) {
    val c = IdjThemeColors
    Column(Modifier.padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        GlassSearchField(search, onSearchChange, placeholder = "搜索插件名、ID 或来源", minHeight = 40.dp)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                WorkbenchChip("全部 $totalCount", filter == "all") { onFilterChange("all") }
                WorkbenchChip("已启用", filter == "enabled", tint = c.ok) { onFilterChange("enabled") }
                if (disabledCount > 0) WorkbenchChip("已停用 $disabledCount", filter == "disabled") { onFilterChange("disabled") }
                if (updatableCount > 0) WorkbenchChip("可更新 $updatableCount", filter == "updatable", tint = c.accentWarm) { onFilterChange("updatable") }
                if (loginCount > 0) WorkbenchChip("需登录 $loginCount", filter == "login") { onFilterChange("login") }
                if (adultCount > 0) WorkbenchChip("18+ $adultCount", filter == "adult", tint = c.danger) { onFilterChange("adult") }
            }
            if (showFoldToggle) {
                Box(
                    Modifier.clip(CircleShape).background(c.card).border(0.8.dp, c.cardBorder, CircleShape)
                        .clickable(onClick = onToggleFoldAll).padding(horizontal = 9.dp, vertical = 5.dp),
                ) {
                    Text(if (anyCollapsed) "全展开" else "全收起", color = c.secondary, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun BucketHeaderRow(
    style: BucketStyle,
    enabledCount: Int,
    totalCount: Int,
    updatesCount: Int,
    collapsed: Boolean,
    batchMode: Boolean,
    allSelectedInBucket: Boolean,
    allEnabled: Boolean,
    onToggleCollapse: () -> Unit,
    onToggleBucketSelect: () -> Unit,
    onToggleBucketEnabled: () -> Unit,
) {
    val c = IdjThemeColors
    val shape = if (collapsed) RoundedCornerShape(16.dp) else RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp)
    Row(
        Modifier.fillMaxWidth()
            .padding(top = 6.dp)
            .clip(shape)
            .background(c.card)
            .border(0.8.dp, c.cardBorder, shape)
            .clickable(onClick = onToggleCollapse)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(if (collapsed) Icons.AutoMirrored.Filled.KeyboardArrowRight else Icons.Outlined.ExpandMore, null, tint = c.secondary, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(6.dp))
        Box(Modifier.size(28.dp).clip(RoundedCornerShape(8.dp)).background(style.tint.copy(alpha = 0.16f)), contentAlignment = Alignment.Center) {
            Icon(style.icon, null, tint = style.tint, modifier = Modifier.size(16.dp))
        }
        Spacer(Modifier.width(10.dp))
        Text(style.label, color = c.text, fontSize = 15.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.width(8.dp))
        Text(
            "$enabledCount/$totalCount",
            color = c.secondary,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            fontFamily = FontFamily.Monospace,
            modifier = Modifier.clip(CircleShape).background(c.glass).padding(horizontal = 7.dp, vertical = 2.dp),
        )
        if (updatesCount > 0) {
            Spacer(Modifier.width(6.dp))
            MiniBadge("$updatesCount 更新", c.accentWarm, c.warmSoft)
        }
        Spacer(Modifier.weight(1f))
        if (batchMode) {
            Text(
                if (allSelectedInBucket) "取消本组" else "全选本组",
                color = c.accent,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clip(CircleShape).clickable(onClick = onToggleBucketSelect).padding(horizontal = 8.dp, vertical = 4.dp),
            )
        } else {
            Text(
                if (allEnabled) "全停" else "全开",
                color = if (allEnabled) c.secondary else style.tint,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clip(CircleShape)
                    .background(if (allEnabled) c.glass else style.tint.copy(alpha = 0.15f))
                    .clickable(onClick = onToggleBucketEnabled)
                    .padding(horizontal = 10.dp, vertical = 4.dp),
            )
        }
    }
}

@Composable
private fun SubscriptionSummaryCard(
    sub: PluginSubscription,
    visibleCount: Int,
    installedCount: Int,
    updatableCount: Int,
    showCmsCount: Boolean,
    onClick: () -> Unit,
) {
    val c = IdjThemeColors
    val errText = sub.error?.takeIf { it.isNotBlank() }
    val dotColor = when {
        errText != null -> c.danger
        updatableCount > 0 -> c.accentWarm
        else -> c.ok
    }
    Row(
        Modifier.fillMaxWidth().padding(bottom = 10.dp).dsCard(16.dp).rowClick(onClick = onClick).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(9.dp).clip(CircleShape).background(dotColor))
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(sub.name.ifEmpty { sub.url }, color = c.text, fontSize = 15.5.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(errText ?: sub.url, color = if (errText != null) c.danger else c.secondary, fontSize = 11.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                MiniBadge("$visibleCount 插件", c.secondary, c.glass)
                if (installedCount > 0) MiniBadge("已装 $installedCount", c.ok, c.okSoft)
                if (updatableCount > 0) MiniBadge("可更新 $updatableCount", c.accentWarm, c.warmSoft)
                if (showCmsCount) MiniBadge("${sub.cms.size} 采集站", c.secondary, c.glass)
            }
        }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.secondary, modifier = Modifier.size(20.dp))
    }
}

@Composable
private fun FloatingBatchBar(
    visible: Boolean,
    selectedIds: MutableList<String>,
    filteredIds: List<String>,
    onBatchEnable: (Boolean) -> Unit,
    onRequestBatchDelete: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = IdjThemeColors
    AnimatedVisibility(visible = visible, modifier = modifier, enter = Motion.riseEnter, exit = Motion.riseExit) {
        val count = selectedIds.size
        val allSelected = filteredIds.isNotEmpty() && filteredIds.all { it in selectedIds }
        Row(
            Modifier.glassSurface(RoundedCornerShape(50), shadowRadius = 18.dp, fallbackAlpha = 2.4f).padding(horizontal = 14.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text("已选 $count", color = c.text, fontSize = 13.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
            BatchPill(if (allSelected) "全不选" else "全选", c.text, c.glass) {
                if (allSelected) selectedIds.removeAll(filteredIds.toSet())
                else filteredIds.forEach { if (it !in selectedIds) selectedIds.add(it) }
            }
            BatchPill("启用", if (count > 0) c.ok else c.tertiary, if (count > 0) c.okSoft else c.glass, enabled = count > 0) { onBatchEnable(true) }
            BatchPill("停用", if (count > 0) c.text else c.tertiary, c.glass, enabled = count > 0) { onBatchEnable(false) }
            BatchPill("卸载", if (count > 0) c.danger else c.tertiary, if (count > 0) c.dangerSoft else c.glass, enabled = count > 0, onClick = onRequestBatchDelete)
        }
    }
}

@Composable
private fun HealthStatCard(
    modifier: Modifier,
    label: String,
    value: String,
    suffix: String,
    dotColor: Color,
    valueColor: Color = IdjThemeColors.text,
    active: Boolean = false,
    onClick: () -> Unit,
) {
    val c = IdjThemeColors
    val shape = RoundedCornerShape(14.dp)
    Column(
        modifier.clip(shape)
            .background(if (active) c.accentSoft else c.card)
            .border(0.8.dp, if (active) c.accentLine else c.cardBorder, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 11.dp, vertical = 9.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
            Text(label, color = c.secondary, fontSize = 11.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Row(verticalAlignment = Alignment.Bottom) {
            Text(value, color = valueColor, fontSize = 18.sp, fontWeight = FontWeight.ExtraBold, fontFamily = FontFamily.Monospace)
            if (suffix.isNotEmpty()) {
                Text(suffix, color = c.secondary, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, modifier = Modifier.padding(bottom = 1.dp))
            }
        }
    }
}

@Composable
private fun WorkbenchChip(label: String, selected: Boolean, tint: Color = IdjThemeColors.accent, onClick: () -> Unit) {
    val c = IdjThemeColors
    Box(
        Modifier.clip(CircleShape)
            .background(if (selected) tint.copy(alpha = 0.18f) else c.card)
            .border(0.8.dp, if (selected) tint.copy(alpha = 0.55f) else c.cardBorder, CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 11.dp, vertical = 5.dp),
    ) {
        Text(label, color = if (selected) tint else c.secondary, fontSize = 12.sp, fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium, maxLines = 1)
    }
}

@Composable
private fun MiniBadge(text: String, fg: Color, bg: Color) {
    Text(
        text,
        color = fg,
        fontSize = 10.5.sp,
        fontWeight = FontWeight.SemiBold,
        maxLines = 1,
        modifier = Modifier.clip(CircleShape).background(bg).padding(horizontal = 7.dp, vertical = 2.dp),
    )
}

@Composable
private fun BatchPill(label: String, fg: Color, bg: Color, enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        Modifier.clip(CircleShape).background(bg).clickable(enabled = enabled, onClick = onClick).padding(horizontal = 11.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, color = fg, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
private fun EmptyWorkbenchCard(icon: ImageVector, title: String, sub: String, actionLabel: String, onAction: () -> Unit) {
    val c = IdjThemeColors
    Column(
        Modifier.fillMaxWidth().dsCard(18.dp).padding(horizontal = 20.dp, vertical = 26.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(Modifier.size(42.dp).clip(RoundedCornerShape(12.dp)).background(c.accentSoft), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = c.accent, modifier = Modifier.size(22.dp))
        }
        Text(title, color = c.text, fontSize = 15.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        Text(sub, color = c.secondary, fontSize = 12.5.sp, lineHeight = 18.sp, textAlign = TextAlign.Center)
        Spacer(Modifier.height(4.dp))
        PillButton(actionLabel, small = true, height = 34.dp, onClick = onAction)
    }
}

@Composable
private fun WorkbenchPluginRow(
    title: String,
    tags: List<String>,
    sub: String,
    on: Boolean,
    hasUpdate: Boolean,
    batchMode: Boolean,
    selected: Boolean,
    onToggle: (Boolean) -> Unit,
    extraActions: List<Pair<String, () -> Unit>>,
    onRemove: () -> Unit,
) {
    val c = IdjThemeColors
    var menu by remember { mutableStateOf(false) }
    val dotColor = when { hasUpdate -> c.accentWarm; on -> c.ok; else -> c.tertiary }
    Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 9.dp, bottom = 9.dp), verticalAlignment = Alignment.CenterVertically) {
        if (batchMode) {
            Icon(if (selected) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, null, tint = if (selected) c.accent else c.tertiary, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(12.dp))
        } else {
            Box(Modifier.size(8.dp).clip(CircleShape).background(dotColor))
            Spacer(Modifier.width(12.dp))
        }
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, color = if (on) c.text else c.secondary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                tags.forEach { t ->
                    when (t) {
                        "可更新" -> MiniBadge(t, c.accentWarm, c.warmSoft)
                        "已登录" -> MiniBadge(t, c.ok, c.okSoft)
                        "18+" -> MiniBadge(t, c.danger, c.dangerSoft)
                        else -> Tag(t)
                    }
                }
            }
            Text(sub, color = c.secondary, fontSize = 11.5.sp, lineHeight = 16.sp, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
        }
        if (!batchMode) {
            Spacer(Modifier.width(6.dp))
            GlassSwitch(on, onToggle, label = title)
            Box {
                PlainIconButton(Icons.Rounded.MoreHoriz, "更多：$title", tint = c.secondary) { menu = true }
                GlassMenu(menu, { menu = false }) {
                    extraActions.forEach { (label, action) -> GlassMenuItem(label) { menu = false; action() } }
                    GlassMenuDivider()
                    GlassMenuItem("卸载", icon = Icons.Outlined.Delete, destructive = true) { menu = false; onRemove() }
                }
            }
        } else {
            Spacer(Modifier.width(10.dp))
        }
    }
}

@Composable
private fun SourceRow(
    icon: ImageVector,
    title: String,
    tags: List<String>,
    sub: String,
    on: Boolean,
    onToggle: (Boolean) -> Unit,
    extraActions: List<Pair<String, () -> Unit>> = emptyList(),
    onRemove: () -> Unit,
) {
    val c = IdjThemeColors
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = if (on) c.accent else c.secondary, modifier = Modifier.size(22.dp))
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, color = c.text, fontSize = 15.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                tags.forEach { Tag(it) }
            }
            Text(sub, color = c.secondary, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
        }
        Spacer(Modifier.width(8.dp))
        GlassSwitch(on, onToggle, label = title)
        Box {
            PlainIconButton(Icons.Rounded.MoreHoriz, "更多：$title", tint = c.secondary) { menu = true }
            GlassMenu(menu, { menu = false }) {
                extraActions.forEach { (label, action) -> GlassMenuItem(label) { menu = false; action() } }
                GlassMenuItem("删除", icon = Icons.Outlined.Delete, destructive = true) { menu = false; onRemove() }
            }
        }
    }
}

@Composable
private fun EntryRow(title: String, tags: List<String>, action: String?, sub: String? = null, padded: Boolean = false, onAction: () -> Unit) {
    val c = IdjThemeColors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp)
            .padding(start = if (padded) 14.dp else 0.dp, end = if (padded) 8.dp else 0.dp, top = if (padded) 8.dp else 0.dp, bottom = if (padded) 8.dp else 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(title, color = c.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                tags.forEach { t ->
                    when (t) {
                        "可更新" -> MiniBadge(t, c.accentWarm, c.warmSoft)
                        "18+" -> MiniBadge(t, c.danger, c.dangerSoft)
                        else -> Tag(t)
                    }
                }
            }
            sub?.takeIf { it.isNotBlank() }?.let {
                Text(it, color = c.secondary, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
            }
        }
        if (action != null) TextAction(action, onClick = onAction) else Text("已安装", color = c.ok, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 12.dp))
    }
}

@Composable
private fun PluginDomainsDialog(
    pluginId: String,
    pluginName: String,
    store: PluginStore,
    onDismiss: () -> Unit,
    onToast: (String?, String?) -> Unit,
) {
    val c = IdjThemeColors
    val manifest = remember(pluginId) { store.manifest(pluginId) }
    val builtinDomains = remember(manifest) {
        ((manifest?.httpDomains ?: emptyList()) + (manifest?.mediaDomains ?: emptyList())).distinct()
    }
    val pluginEntry = store.plugins.firstOrNull { it.id == pluginId }
    val extraDomains = pluginEntry?.extraDomains.orEmpty()
    var input by remember { mutableStateOf("") }

    fun submitNewDomain() {
        val raw = input.trim().removePrefix("https://").removePrefix("http://").substringBefore('/')
        if (raw.isEmpty()) return
        if (store.addDomain(pluginId, raw)) {
            input = ""
            onToast("已添加域名权限：$raw", null)
        } else {
            onToast(null, "域名格式不合法（支持 example.com 或 *.example.com，不支持纯 IP）")
        }
    }

    androidx.compose.ui.window.Dialog(
        onDismissRequest = onDismiss,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Column(
            Modifier
                .padding(horizontal = 20.dp)
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .heightIn(min = 260.dp, max = 580.dp)
                .glassSurface(RoundedCornerShape(24.dp), shadowRadius = 24.dp, fallbackAlpha = 2.4f)
                .padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Column(Modifier.fillMaxWidth()) {
                Text("$pluginName · 域名权限", color = c.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("当插件站点更换域名或使用新图床时，可手动添加或由拦截弹窗自动加入。", color = c.secondary, fontSize = 12.sp, lineHeight = 17.sp)
            }

            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.weight(1f)) {
                    GlassTextField(
                        input,
                        { input = it },
                        placeholder = "example.com 或 *.example.com",
                        keyboardOptions = UrlKeyboard,
                        keyboardActions = KeyboardActions(onDone = { submitNewDomain() }),
                    )
                }
                PillButton(
                    title = "添加",
                    small = true,
                    enabled = input.trim().isNotEmpty(),
                ) {
                    submitNewDomain()
                }
            }

            LazyColumn(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(c.bg.copy(alpha = 0.55f))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (extraDomains.isNotEmpty()) {
                    item("hdr_extra") {
                        Text("已手动/弹窗授权（${extraDomains.size}）", color = c.accent, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    }
                    items(extraDomains, key = { "extra_$it" }) { dom ->
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(dom, color = c.text, fontSize = 13.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f))
                            app.iduanju.ui.components.GlassTextButton("移除", color = c.danger, fontSize = 12.5.sp) {
                                store.removeDomain(pluginId, dom)
                                onToast("已移除域名权限：$dom", null)
                            }
                        }
                    }
                }
                item("hdr_builtin") {
                    Text(
                        "清单声明域名（${builtinDomains.size}）",
                        color = c.secondary,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(top = if (extraDomains.isNotEmpty()) 6.dp else 0.dp),
                    )
                }
                if (builtinDomains.isEmpty()) {
                    item("empty_builtin") {
                        Text("清单未声明固定域名", color = c.tertiary, fontSize = 12.sp)
                    }
                } else {
                    items(builtinDomains, key = { "builtin_$it" }) { dom ->
                        Text(dom, color = c.secondary, fontSize = 12.5.sp, fontFamily = FontFamily.Monospace)
                    }
                }
            }

            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextAction("关闭", onClick = onDismiss)
            }
        }
    }
}

@Composable
private fun PluginLogDialog(
    pluginId: String,
    pluginName: String,
    store: PluginStore,
    onDismiss: () -> Unit,
    onToast: (String) -> Unit,
) {
    val c = IdjThemeColors
    val clip = LocalClipboardManager.current
    var lines by remember(pluginId) { mutableStateOf(store.logLines(pluginId)) }
    androidx.compose.ui.window.Dialog(
        onDismissRequest = onDismiss,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Column(
            Modifier
                .padding(horizontal = 20.dp)
                .widthIn(max = 520.dp)
                .fillMaxWidth()
                .heightIn(min = 240.dp, max = 560.dp)
                .glassSurface(RoundedCornerShape(24.dp), shadowRadius = 24.dp, fallbackAlpha = 2.4f)
                .padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("$pluginName 运行日志", color = c.text, fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("共 ${lines.size} 条记录", color = c.secondary, fontSize = 12.sp)
                }
                TextAction("刷新") { lines = store.logLines(pluginId) }
                if (lines.isNotEmpty()) {
                    TextAction("复制") {
                        clip.setText(androidx.compose.ui.text.AnnotatedString(lines.joinToString("\n")))
                        onToast("已复制运行日志")
                    }
                    app.iduanju.ui.components.GlassTextButton("清空", color = c.danger, fontSize = 13.sp) {
                        store.clearLogs(pluginId)
                        lines = emptyList()
                        onToast("已清空「$pluginName」运行日志")
                    }
                }
            }
            if (lines.isEmpty()) {
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    Text("暂无运行日志", color = c.tertiary, fontSize = 13.sp)
                }
            } else {
                LazyColumn(
                    Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(c.bg.copy(alpha = 0.55f))
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(lines.asReversed()) { line ->
                        Text(
                            line,
                            color = c.text,
                            fontSize = 11.5.sp,
                            lineHeight = 16.sp,
                            fontFamily = FontFamily.Monospace,
                        )
                    }
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextAction("关闭", onClick = onDismiss)
            }
        }
    }
}

private val UrlKeyboard = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done, autoCorrectEnabled = false)

@Composable
private fun InputDialog(title: String, hint: String, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var text by remember { mutableStateOf("") }
    val trimmed = text.trim()
    val ready = trimmed.isNotEmpty()
    GlassConfirm(onDismiss, title, "添加", { onDone(trimmed) }, message = hint, confirmEnabled = ready) {
        GlassTextField(text, { text = it }, placeholder = "https://…", keyboardOptions = UrlKeyboard, keyboardActions = KeyboardActions(onDone = { if (ready) onDone(trimmed) }))
    }
}

@Composable
private fun PasteDialog(onDismiss: () -> Unit, onDone: (String) -> Unit) {
    val clip = LocalClipboardManager.current
    var text by remember { mutableStateOf("") }
    GlassConfirm(onDismiss, "粘贴插件内容", "安装", { onDone(text) }, confirmEnabled = text.isNotBlank()) {
        GlassTextField(text, { text = it }, placeholder = ".idjplugin、M3U 频道列表或 TVBox JSON 配置", singleLine = false, minLines = 5, maxLines = 8, fontSize = 13.sp)
        TextAction("从剪贴板粘贴") { clip.getText()?.text?.let { text = it } }
    }
}

@Composable
private fun CMSDialog(adultUnlocked: Boolean, onDismiss: () -> Unit, onDone: (String, String, Boolean) -> Unit) {
    var name by remember { mutableStateOf("") }
    var api by remember { mutableStateOf("") }
    var adult by remember { mutableStateOf(false) }
    val ready = api.trim().isNotEmpty()
    GlassConfirm(onDismiss, "添加采集站", "添加", { onDone(name.trim(), api.trim(), adultUnlocked && adult) }, message = "支持 http(s)://，http 地址会自动改用 https；如需纯 http / IP 接口请在「TVBox 配置 → 手动加站」添加。", confirmEnabled = ready) {
        GlassTextField(name, { name = it }, label = "名称（可空）")
        Spacer(Modifier.height(10.dp))
        GlassTextField(api, { api = it }, label = "采集接口", placeholder = "https://…/api.php/provide/vod/", keyboardOptions = UrlKeyboard, keyboardActions = KeyboardActions(onDone = { if (ready) onDone(name.trim(), api.trim(), adultUnlocked && adult) }))
        if (adultUnlocked) CheckRow("成人站（解锁成人内容后才显示）", adult, { adult = it })
    }
}

private fun typeLabel(t: String) = when (t) { "video" -> "长视频"; "shortdrama" -> "短剧"; "comic" -> "漫画"; "live" -> "直播"; "music" -> "音乐"; "novel" -> "小说"; else -> t }
private fun originLabel(o: String) = when {
    o == "内置" -> "i短剧"; o == "paste" -> "粘贴"; o == "file" -> "文件"; o.startsWith("订阅：") -> "订阅"
    o.startsWith("https://") -> runCatching { java.net.URI(o).host }.getOrNull() ?: "网址"; else -> o
}
