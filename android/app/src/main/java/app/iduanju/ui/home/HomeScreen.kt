package app.iduanju.ui.home

import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import app.iduanju.ui.components.*
import dev.chrisbanes.haze.hazeSource

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.FilterList
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.outlined.Bolt
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Dns
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Extension
import androidx.compose.material.icons.outlined.FilterAltOff
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.Widgets
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material.icons.rounded.Headphones
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.VerticalAlignTop
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.zIndex
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.LockOpen
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.iduanju.IdjApp
import app.iduanju.core.cms.CMSSite
import app.iduanju.core.hongguo.HGRankGenre
import app.iduanju.core.hongguo.HGRankSub
import app.iduanju.core.hongguo.HGSeries
import app.iduanju.data.WatchProgress
import app.iduanju.plugin.PluginStore
import app.iduanju.ui.Routes
import app.iduanju.ui.theme.IdjThemeColors
import coil.compose.AsyncImage
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.togetherWith
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Mirrors iOS HomeSource / HomeTab (HomeView.swift). */
enum class HomeSource(val label: String) { hongguo("红果"), huangguo("黄果"), ai("AI剧"), channels("频道"), manga("漫画"), novel("小说") }

sealed class HomeTab(val subLabel: String) {
    data class Hongguo(val g: HGRankGenre) : HomeTab(
        when (g) { HGRankGenre.all -> "全部榜单"; HGRankGenre.ai -> "红果 AI剧"; else -> g.label }
    )
    data object ActorRank : HomeTab("剧星榜")
}

fun HomeSource.subs(): List<HomeTab> = when (this) {
    HomeSource.hongguo -> listOf(HomeTab.Hongguo(HGRankGenre.all), HomeTab.Hongguo(HGRankGenre.human), HomeTab.Hongguo(HGRankGenre.comic), HomeTab.ActorRank)
    HomeSource.ai -> listOf(HomeTab.Hongguo(HGRankGenre.ai))
    else -> emptyList()
}

sealed interface BoardSpec {
    val id: String
    val title: String
    val isRank: Boolean
    val route: String
    fun fetch(page: Int = 1, offset: Int = 0, sessionId: String? = null, seenIds: List<String> = emptyList()): app.iduanju.core.hongguo.HGPage

    data class Hongguo(val genre: HGRankGenre, val sub: HGRankSub) : BoardSpec {
        override val id get() = "hg-${genre.name}-${sub.name}"
        override val title get() = (if (genre == HGRankGenre.all) "" else genre.label) + sub.label + "榜"
        override val isRank get() = true
        override val route get() = "board/${genre.name}/${sub.name}"
        override fun fetch(page: Int, offset: Int, sessionId: String?, seenIds: List<String>) =
            IdjApp.instance.hongguo.rank(sub, genre, offset, seenIds)
    }

    data class Plugin(val pluginId: String, val catId: String, override val title: String, override val isRank: Boolean = false) : BoardSpec {
        override val id get() = "pl-$pluginId-$catId"
        override val route get() = "plugin-board/${android.net.Uri.encode(pluginId)}/${android.net.Uri.encode(catId)}/${android.net.Uri.encode(title)}/$isRank"
        override fun fetch(page: Int, offset: Int, sessionId: String?, seenIds: List<String>) =
            IdjApp.instance.plugins.video(pluginId).listBoard(catId, page = page, offset = if (seenIds.isEmpty()) null else offset, sessionId = sessionId, seenIds = seenIds)
    }
}

/** First-page cache per board (iOS BoardCache). */
object BoardCache {
    val items = mutableStateMapOf<String, List<HGSeries>>()
    val failed = mutableStateMapOf<String, String>()
    private val loading = HashSet<String>()
    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.Main.immediate)

    fun seed(boardId: String, list: List<HGSeries>) {
        if (list.isNotEmpty() && !items.containsKey(boardId)) {
            items[boardId] = list.distinctBy { it.seriesId }
            failed.remove(boardId)
        }
    }

    fun invalidate(pluginId: String) {
        val prefix = "pl-$pluginId-"
        items.keys.filter { it.startsWith(prefix) }.forEach { items.remove(it) }
        failed.keys.filter { it.startsWith(prefix) }.forEach { failed.remove(it) }
    }

    fun clearAll() {
        items.clear()
        failed.clear()
    }

    /** The running request (null when there is nothing to load), for callers that show its progress. */
    fun load(b: BoardSpec, force: Boolean = false): kotlinx.coroutines.Job? {
        synchronized(loading) { if (b.id in loading || (!force && items.containsKey(b.id))) return null; loading.add(b.id) }
        // Repository lifetime, not the current composition: even an early navigation away keeps the result.
        return scope.launch {
            try {
                android.util.Log.i("IDJ", "board fetch ${b.id}")
                val r = withContext(Dispatchers.IO) { b.fetch(page = 1).items }
                items[b.id] = r.distinctBy { it.seriesId }; failed.remove(b.id)
            } catch (e: kotlinx.coroutines.CancellationException) { throw e
            } catch (e: Exception) { failed[b.id] = e.message ?: "加载失败"; android.util.Log.w("IDJ", "board ${b.id} failed: $e") }
            finally { synchronized(loading) { loading.remove(b.id) } }
        }
    }
}

object HomeFmt {
    fun count(n: Long): String = when {
        n >= 100_000_000 -> String.format("%.1f亿", n / 100_000_000.0)
        n >= 10_000 -> String.format("%.1f万", n / 10_000.0)
        else -> n.toString()
    }
    fun metaLine(s: HGSeries): String = when {
        s.episodeCount > 0 && s.playCount > 0 -> "${s.episodeCount}集 · ${count(s.playCount)}热度"
        s.episodeCount > 0 -> "${s.episodeCount}集"
        s.playCount > 0 -> count(s.playCount) + "热度"
        else -> s.subtitle ?: ""
    }
    fun meta(s: HGSeries): String {
        val genres = s.tags.take(2).joinToString(" · ")
        val parts = listOfNotNull(genres.ifEmpty { null }, if (s.episodeCount > 0) "${s.episodeCount}集" else null)
        return if (parts.isEmpty()) metaLine(s) else parts.joinToString(" · ")
    }
    /** Only 「更新至N集 / 全N集」. */
    fun progress(s: HGSeries): String? {
        s.subtitle?.let { if (it.contains("更新至") || it.startsWith("全")) return it }
        return if (s.episodeCount > 0) "全${s.episodeCount}集" else null
    }
}

fun formatCount(n: Long) = HomeFmt.count(n)

private enum class HomePageKind(val label: String) {
    BUILTIN("内置"), CMS("采集站"), PLUGIN("插件"), FEATURE("功能");
    val isImported: Boolean get() = this == CMS || this == PLUGIN
}

/** Cross-screen handoff when user picks "仅搜此文件夹" from a Home folder long-press menu. */
object SearchFolderJump {
    var folderId: String? = null
}

/** One home page: a built-in source, a 采集站 or a plugin. [key] is stable across label / order changes. */
private data class HomePageRef(
    val key: String,
    val rawLabel: String,
    val target: Any,
    val kind: HomePageKind,
) {
    val label: String get() = IdjApp.instance.settings.displayLabel(key, rawLabel)
    val canHideFromHome: Boolean get() = key != "empty-plugins"
}

private sealed interface HomeTopEntry {
    val token: String
    data class Source(val page: HomePageRef) : HomeTopEntry {
        override val token: String get() = page.key
    }
    data class Folder(val folder: app.iduanju.data.HomeFolder, val members: List<HomePageRef>) : HomeTopEntry {
        override val token: String get() = "folder:" + folder.id
    }
}

private fun folderIconVector(icon: String, locked: Boolean): ImageVector = when {
    locked -> Icons.Outlined.Lock
    icon == "bolt" -> Icons.Outlined.Bolt
    icon == "film" -> Icons.Outlined.Movie
    icon == "server" -> Icons.Outlined.Dns
    else -> Icons.Outlined.Folder
}

private fun homeTopBarEntries(allManageable: List<HomePageRef> = allManageableHomePages()): List<HomeTopEntry> {
    val settings = IdjApp.instance.settings
    val byKey = allManageable.associateBy { it.key }
    val claimed = HashSet<String>()
    val validFolders = LinkedHashMap<String, Pair<app.iduanju.data.HomeFolder, List<HomePageRef>>>()

    for (f in settings.homeFolders) {
        val members = f.sourceKeys.mapNotNull { k ->
            val p = byKey[k]
            if (p != null && claimed.add(k)) p else null
        }
        if (members.isNotEmpty()) {
            validFolders[f.id] = f to members
        }
    }

    val rawTokens = ArrayList<String>()
    val seen = HashSet<String>()
    for (f in settings.homeFolders) {
        if (f.id in validFolders) {
            val tok = "folder:${f.id}"
            if (seen.add(tok)) rawTokens += tok
        }
    }
    for (p in allManageable) {
        if (p.key !in claimed && !settings.isHiddenOnHome(p.key)) {
            if (seen.add(p.key)) rawTokens += p.key
        }
    }

    val ordered = settings.orderedKeys(rawTokens)
    val out = ArrayList<HomeTopEntry>(ordered.size)
    for (tok in ordered) {
        if (tok.startsWith("folder:")) {
            val fid = tok.removePrefix("folder:")
            validFolders[fid]?.let { (f, m) -> out += HomeTopEntry.Folder(f, m) }
        } else {
            byKey[tok]?.let { out += HomeTopEntry.Source(it) }
        }
    }
    if (out.isEmpty() && allManageable.isNotEmpty()) {
        out += HomeTopEntry.Source(allManageable.first())
    }
    return out
}

/** All enabled sources/features eligible for Home, including folded ones, in user's persisted custom order. */
private fun allManageableHomePages(): List<HomePageRef> {
    val app = IdjApp.instance
    val adult = app.cms.adultUnlocked
    fun built(s: HomeSource, kind: HomePageKind = HomePageKind.FEATURE) = HomePageRef(s.name, s.label, s, kind)
    val dynamicSources = buildList {
        app.plugins.visible(adult).filter { it.type == "video" || it.type == "shortdrama" }
            .forEach { add(HomePageRef("plugin:" + it.id, it.name, it, HomePageKind.PLUGIN)) }
        if (app.settings.enableCMS) {
            app.cms.visibleSites.filterNot { it.origin.equals("TVBox", ignoreCase = true) || it.origin.startsWith("TVBox") }
                .forEach { add(HomePageRef("cms:" + it.key, it.name, it, HomePageKind.CMS)) }
        }
    }
    val raw = buildList {
        if (dynamicSources.isEmpty()) add(HomePageRef("empty-plugins", "发现", "empty-plugins", HomePageKind.FEATURE))
        else addAll(dynamicSources)
        if (app.settings.showChannelsTab) add(built(HomeSource.channels, HomePageKind.FEATURE))
        if (app.settings.showMangaTab) add(built(HomeSource.manga, HomePageKind.FEATURE))
    }
    val byKey = raw.associateBy { it.key }
    return app.settings.orderedKeys(raw.map { it.key }).mapNotNull { byKey[it] }
}

private fun homePages(): List<HomePageRef> {
    val settings = IdjApp.instance.settings
    val all = allManageableHomePages()
    val entries = homeTopBarEntries(all)
    val flat = buildList {
        for (e in entries) {
            when (e) {
                is HomeTopEntry.Source -> add(e.page)
                is HomeTopEntry.Folder -> {
                    if (!e.folder.locked || e.folder.id in settings.unlockedFolderIds) {
                        addAll(e.members)
                    }
                }
            }
        }
    }
    return flat.ifEmpty { all.take(1) }
}

/** A feed tells the home header whether it is scrolled; the header then pins (iOS `onScrolled`). */
internal val LocalFeedScrolled = staticCompositionLocalOf<(Boolean) -> Unit> { {} }

@Composable
internal fun ReportScrolled(scrolled: () -> Boolean) {
    val report = LocalFeedScrolled.current
    val latest by rememberUpdatedState(scrolled)
    LaunchedEffect(report) { snapshotFlow { latest() }.collect { report(it) } }
}

@Composable
internal fun ReportScrolled(list: LazyListState) = ReportScrolled { list.firstVisibleItemIndex > 0 || list.firstVisibleItemScrollOffset > 12 }

/** Space the floating tab bar (beside the tablet rail: only the system bar) covers at the bottom of a root page. */
@Composable
internal fun rootBottomInset(): Dp =
    WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + if (LocalLayoutMetrics.current.useRail) 8.dp else 72.dp

@Composable
fun HomeScreen(onOpenDetail: (String) -> Unit, onSearch: () -> Unit = {}, onPlay: (String) -> Unit = {}, onOpenManga: (String) -> Unit = {}, onImmersiveChanged: (Boolean) -> Unit = {}) {
    val c = IdjThemeColors
    val settings = IdjApp.instance.settings
    val allManageable by remember { derivedStateOf { allManageableHomePages() } }
    val topEntries by remember { derivedStateOf { homeTopBarEntries(allManageable) } }
    val pages by remember { derivedStateOf { homePages() } }
    val pager = rememberPagerState { pages.size }
    var editingFolder by remember { mutableStateOf<app.iduanju.data.HomeFolder?>(null) }
    var showCreateFolder by remember { mutableStateOf(false) }
    var createFolderSeedKey by remember { mutableStateOf<String?>(null) }
    var renamingPage by remember { mutableStateOf<HomePageRef?>(null) }
    var homeToast by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(homeToast) {
        if (homeToast != null) { delay(2200); homeToast = null }
    }
    LaunchedEffect(pages.size) {
        if (pages.isNotEmpty() && pager.currentPage >= pages.size) {
            pager.scrollToPage(pages.lastIndex)
        }
    }
    LaunchedEffect(HomeJump.label, pages.size) {
        val label = HomeJump.label ?: return@LaunchedEffect
        val i = pages.indexOfFirst { it.label == label }
        if (i >= 0) { pager.scrollToPage(i); HomeJump.label = null }
    }
    val scope = rememberCoroutineScope()
    var tabScrollJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    val jumpToPage: (Int) -> Unit = { target ->
        val clamped = target.coerceIn(0, (pages.size - 1).coerceAtLeast(0))
        tabScrollJob?.cancel()
        tabScrollJob = scope.launch {
            // Direct jump across >1 tab prevents sweeping intermediate plugin tabs and cancelled-animation snap-backs.
            if (kotlin.math.abs(clamped - pager.currentPage) <= 1) {
                pager.animateScrollToPage(clamped)
            } else {
                pager.scrollToPage(clamped)
            }
        }
    }
    val scrolled = remember { mutableStateMapOf<String, Boolean>() }
    val current by remember { derivedStateOf { pages[pager.currentPage.coerceIn(0, pages.size - 1)] } }
    LaunchedEffect(current.key) {
        val f = settings.homeFolders.firstOrNull { current.key in it.sourceKeys }
        if (f != null) settings.setFolderLastActive(f.id, current.key)
    }
    val activeFolderEntry by remember {
        derivedStateOf {
            topEntries.filterIsInstance<HomeTopEntry.Folder>().firstOrNull { e ->
                (!e.folder.locked || e.folder.id in settings.unlockedFolderIds) && e.members.any { it.key == current.key }
            }
        }
    }
    val density = LocalDensity.current
    // 漫画 / 小说 own their lists, so their scroll is followed from outside; the other feeds report it (ReportScrolled).
    val feedScrollConnection = remember(density) {
        val offsets = HashMap<String, Float>()
        val threshold = with(density) { 8.dp.toPx() }
        object : androidx.compose.ui.input.nestedscroll.NestedScrollConnection {
            override fun onPostScroll(consumed: Offset, available: Offset, source: androidx.compose.ui.input.nestedscroll.NestedScrollSource): Offset {
                val page = current
                if (page.target != HomeSource.manga && page.target != HomeSource.novel) return Offset.Zero
                val v = ((offsets[page.key] ?: 0f) - consumed.y).coerceAtLeast(0f)
                offsets[page.key] = v
                if ((scrolled[page.key] == true) != (v > threshold)) scrolled[page.key] = v > threshold
                return Offset.Zero
            }
        }
    }
    var novelFullScreen by remember { mutableStateOf(false) }
    val immersive by remember { derivedStateOf { current.target == HomeSource.novel && novelFullScreen } }
    LaunchedEffect(immersive) { onImmersiveChanged(immersive) }
    DisposableEffect(Unit) { onDispose { onImmersiveChanged(false) } }
    val pinned by remember { derivedStateOf { scrolled[current.key] == true } }
    val ctx = LocalContext.current
    val navGo = app.iduanju.ui.LocalNavigate.current
    var showOnboarding by remember {
        val sp = ctx.getSharedPreferences("idj", android.content.Context.MODE_PRIVATE)
        val done = sp.getBoolean("stv.onboarding.done", false)
        val empty = IdjApp.instance.plugins.plugins.isEmpty() && IdjApp.instance.cms.sites.isEmpty()
        if (!done && !empty) sp.edit().putBoolean("stv.onboarding.done", true).apply()
        mutableStateOf(!done && empty)
    }
    fun dismissOnboarding() {
        ctx.getSharedPreferences("idj", android.content.Context.MODE_PRIVATE)
            .edit().putBoolean("stv.onboarding.done", true).apply()
        showOnboarding = false
    }

    val haze = remember { dev.chrisbanes.haze.HazeState() }
    Box(Modifier.fillMaxSize().background(c.bg)) {
        Box(Modifier.fillMaxSize()) { AmbientGlow(visible = !pinned) }
        val metrics = LocalLayoutMetrics.current
        Column(Modifier.fillMaxSize().then(if (immersive) Modifier else Modifier.statusBarsPadding())) {
            // header: compact single-row bar on Expanded tablets (72dp rail has top search), 2-row bar on compact/medium.
            if (!immersive) Column(Modifier.dsPinned(pinned, haze).padding(top = 6.dp)) {
                val selectedPage = pager.currentPage.coerceIn(0, (pages.size - 1).coerceAtLeast(0))
                val hasCustomChannels = allManageable.size > 7 || allManageable.size > pages.size || settings.homeFolders.isNotEmpty()
                val channelBtnLabel = if (hasCustomChannels) "频道 · ${allManageable.size}" else "频道"
                val selectFolderAction: (app.iduanju.data.HomeFolder, List<HomePageRef>) -> Unit = { f, members ->
                    if (f.locked && f.id !in settings.unlockedFolderIds) {
                        settings.markFolderUnlocked(f.id, true)
                        homeToast = "已解锁「${f.name}」文件夹"
                    }
                    if (members.any { it.key == current.key }) {
                        editingFolder = f
                    } else {
                        val targetKey = f.lastActiveKey
                        val targetPage = members.firstOrNull { it.key == targetKey } ?: members.firstOrNull()
                        if (targetPage != null) {
                            settings.setFolderLastActive(f.id, targetPage.key)
                            val updated = homePages()
                            val idx = updated.indexOfFirst { it.key == targetPage.key }
                            if (idx >= 0) jumpToPage(idx)
                        }
                    }
                }
                if (metrics.useRail) {
                    Row(
                        Modifier.fillMaxWidth().padding(end = metrics.pagePadding),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.weight(1f)) {
                            ChannelBar(
                                entries = topEntries,
                                activeKey = current.key,
                                onSelectSource = { p ->
                                    val idx = pages.indexOfFirst { it.key == p.key }
                                    if (idx >= 0) jumpToPage(idx)
                                },
                                onSelectFolder = selectFolderAction,
                                onEditFolder = { editingFolder = it },
                                onNewFolderWithSource = { seedKey -> createFolderSeedKey = seedKey; showCreateFolder = true },
                                onRenameSource = { renamingPage = it },
                                onSearchFolder = { fid -> SearchFolderJump.folderId = fid; onSearch() },
                                onToast = { homeToast = it },
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Row(
                            Modifier.height(38.dp)
                                .ymControlSurface(CircleShape, floating = true)
                                .testTag("home.filter").pressClick(label = "筛选与全部频道") { HomeChannelSheetOpen.value = true }
                                .padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Filled.FilterList, null, tint = if (hasCustomChannels) c.accent else c.secondary, modifier = Modifier.size(15.dp))
                            Spacer(Modifier.width(5.dp))
                            Text(channelBtnLabel, color = c.text, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                        }
                    }
                    activeFolderEntry?.let { fe ->
                        FolderMemberStrip(
                            folder = fe.folder,
                            members = fe.members,
                            activeKey = current.key,
                            horizontalPadding = metrics.pagePadding,
                            onSelectMember = { m ->
                                settings.setFolderLastActive(fe.folder.id, m.key)
                                val idx = pages.indexOfFirst { it.key == m.key }
                                if (idx >= 0) jumpToPage(idx)
                            },
                            onManageFolder = { editingFolder = fe.folder },
                            onRenameSource = { renamingPage = it },
                            onToast = { homeToast = it },
                        )
                    }
                } else {
                    Row(
                        Modifier.padding(horizontal = metrics.pagePadding).fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Row(
                            Modifier
                                .weight(1f)
                                .height(42.dp)
                                .continuitySharedBounds(
                                    key = "search-bar-capsule",
                                    durationMs = Motion.MENU_DRAWER,
                                )
                                .ymControlSurface(CircleShape, floating = true)
                                .testTag("home.search")
                                .pressClick(0.98f, label = "搜索") {
                                    activeFolderEntry?.let { SearchFolderJump.folderId = it.folder.id }
                                    onSearch()
                                }
                                .padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Filled.Search, null, tint = c.secondary, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                activeFolderEntry?.let { "在「${it.folder.name}」${it.members.size} 个片源中搜索" } ?: "搜索你想看的作品",
                                color = c.secondary,
                                fontSize = 14.5.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Row(
                            Modifier
                                .height(42.dp)
                                .ymControlSurface(CircleShape, floating = true)
                                .testTag("home.filter")
                                .pressClick(label = "筛选与全部频道") { HomeChannelSheetOpen.value = true }
                                .padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Filled.FilterList, null, tint = if (hasCustomChannels) c.accent else c.secondary, modifier = Modifier.size(15.dp))
                            Spacer(Modifier.width(5.dp))
                            Text(channelBtnLabel, color = c.text, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                        }
                    }
                    Spacer(Modifier.height(10.dp))
                    ChannelBar(
                        entries = topEntries,
                        activeKey = current.key,
                        onSelectSource = { p ->
                            val idx = pages.indexOfFirst { it.key == p.key }
                            if (idx >= 0) jumpToPage(idx)
                        },
                        onSelectFolder = selectFolderAction,
                        onEditFolder = { editingFolder = it },
                        onNewFolderWithSource = { seedKey -> createFolderSeedKey = seedKey; showCreateFolder = true },
                        onRenameSource = { renamingPage = it },
                        onSearchFolder = { fid -> SearchFolderJump.folderId = fid; onSearch() },
                        onToast = { homeToast = it },
                    )
                    activeFolderEntry?.let { fe ->
                        FolderMemberStrip(
                            folder = fe.folder,
                            members = fe.members,
                            activeKey = current.key,
                            horizontalPadding = metrics.pagePadding,
                            onSelectMember = { m ->
                                settings.setFolderLastActive(fe.folder.id, m.key)
                                val idx = pages.indexOfFirst { it.key == m.key }
                                if (idx >= 0) jumpToPage(idx)
                            },
                            onManageFolder = { editingFolder = fe.folder },
                            onRenameSource = { renamingPage = it },
                            onToast = { homeToast = it },
                        )
                    }
                }
                editingFolder?.let { f ->
                    HomeFolderEditorDialog(
                        initialFolder = f,
                        allSources = allManageable,
                        onDismiss = { editingFolder = null },
                        onSave = { updated ->
                            settings.updateFolder(updated)
                            editingFolder = null
                            homeToast = "已保存「${updated.name}」文件夹"
                        },
                        onDissolve = {
                            settings.dissolveFolder(f.id)
                            editingFolder = null
                            homeToast = "已解散「${f.name}」文件夹"
                        },
                    )
                }
                if (showCreateFolder) {
                    HomeFolderEditorDialog(
                        initialFolder = null,
                        seedSourceKey = createFolderSeedKey,
                        allSources = allManageable,
                        onDismiss = { showCreateFolder = false; createFolderSeedKey = null },
                        onSave = { created ->
                            val nf = settings.createFolder(
                                name = created.name,
                                icon = created.icon,
                                sourceKeys = created.sourceKeys,
                                locked = created.locked,
                                insertNearKey = createFolderSeedKey,
                            )
                            showCreateFolder = false
                            createFolderSeedKey = null
                            homeToast = "已新建「${nf.name}」文件夹"
                        },
                    )
                }
                renamingPage?.let { rp ->
                    var draft by remember(rp.key) { mutableStateOf(settings.homeAliases[rp.key] ?: rp.rawLabel) }
                    GlassDialog({ renamingPage = null }, title = "修改顶栏短别名") {
                        Text("修改顶栏短别名", color = c.text, fontSize = 17.sp, fontWeight = FontWeight.Bold)
                        Spacer(Modifier.height(4.dp))
                        Text("原名：${rp.rawLabel}（留空可恢复原名）", color = c.secondary, fontSize = 12.5.sp)
                        Spacer(Modifier.height(10.dp))
                        GlassTextField(draft, { draft = it }, placeholder = "输入顶栏短别名…")
                        Spacer(Modifier.height(14.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            GlassButton("恢复原名", Modifier.weight(1f), ButtonTone.Glass) {
                                settings.setSourceAlias(rp.key, null)
                                renamingPage = null
                            }
                            GlassButton("保存", Modifier.weight(1f), ButtonTone.Tinted) {
                                settings.setSourceAlias(rp.key, draft)
                                renamingPage = null
                            }
                        }
                    }
                }
                if (homeToast != null) {
                    Box(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 4.dp), contentAlignment = Alignment.Center) {
                        Text(
                            homeToast!!,
                            color = c.accent,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.clip(CircleShape).background(c.accentSoft).padding(horizontal = 14.dp, vertical = 5.dp),
                        )
                    }
                }
                if (HomeChannelSheetOpen.value) ChannelSheet(
                    allItems = allManageable,
                    visibleItems = pages,
                    currentKey = pages.getOrNull(selectedPage)?.key.orEmpty(),
                    onDismiss = { HomeChannelSheetOpen.value = false },
                    onPickKey = { key, sub ->
                        val settings = IdjApp.instance.settings
                        if (settings.isHiddenOnHome(key)) settings.setHomeHidden(key, false)
                        HomeChannelSheetOpen.value = false
                        val updated = homePages()
                        val idx = updated.indexOfFirst { it.key == key }
                        if (idx >= 0) {
                            if (sub != null) HomeSubSel.map[updated[idx].label] = sub
                            jumpToPage(idx)
                        }
                    },
                )
                if (showOnboarding) MobileOnboardingSheet(
                    onDismiss = { dismissOnboarding() },
                    onGoPlugins = { dismissOnboarding(); navGo("plugins") },
                    onGoBackup = { dismissOnboarding(); navGo("webdav") },
                )
            }
            HorizontalPager(
                pager,
                Modifier.fillMaxSize()
                    .then(if (android.os.Build.VERSION.SDK_INT >= 31) Modifier.hazeSource(haze) else Modifier)
                    .nestedScroll(feedScrollConnection),
                userScrollEnabled = !immersive,
                beyondViewportPageCount = 0,
                key = { pages.getOrNull(it)?.key ?: it },
            ) { index ->
                val page = pages.getOrElse(index) { pages.first() }
                val primaryKey = pages.firstOrNull { it.kind != HomePageKind.FEATURE }?.key
                val isPrimary = page.key == primaryKey
                val report = remember(page.key) { { on: Boolean -> if ((scrolled[page.key] == true) != on) scrolled[page.key] = on } }
                CompositionLocalProvider(LocalFeedScrolled provides report) {
                    when (val target = page.target) {
                        "empty-plugins" -> HomePluginsEmptyPage()
                        is CMSSite -> SiteFeedPage(target, onOpenDetail, isPrimary = isPrimary)
                        is PluginStore.Installed -> PluginEditorialPage(target, isPrimary = isPrimary, onOpen = onOpenDetail)
                        HomeSource.huangguo -> app.iduanju.huangguo.HuangguoFeedPage(onOpenDetail)
                        HomeSource.manga -> app.iduanju.manga.MangaHomePage(onOpenManga)
                        HomeSource.novel -> app.iduanju.novel.NovelScreen(onBack = {}, embedded = true, onFullScreenChange = { novelFullScreen = it })
                        HomeSource.channels -> app.iduanju.tg.ChannelFeedPage(onPlay)
                        HomeSource.ai -> AiPage(onOpenDetail)
                        else -> FeedPage(target as HomeSource, onOpenDetail)
                    }
                }
            }
        }
    }
}

/** Empty onboarding page shown on 发现 when no video/shortdrama plugins or CMS sites are installed yet. */
@Composable
private fun HomePluginsEmptyPage() {
    val c = IdjThemeColors
    val go = app.iduanju.ui.LocalNavigate.current
    Box(Modifier.fillMaxSize().padding(horizontal = 24.dp), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            EmptyState(
                "暂未安装片源插件",
                note = "App 保持纯净，不内置第三方片源与插件。请前往「我的 → 插件」导入 .idjplugin 插件包或添加订阅，也可向右滑动使用频道、漫画与小说。",
                icon = Icons.Filled.FilterList,
            )
            GlassButton("前往安装插件") { go("plugins") }
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(c.accentSoft)
                    .pressClick(label = "从备份还原") { go("webdav") }
                    .padding(horizontal = 18.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(Icons.Rounded.Download, null, tint = c.accent, modifier = Modifier.size(16.dp))
                Text("从 PC / 手机备份还原 (.idjbackup)", color = c.accent, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

/** First-launch welcome sheet shown once on a fresh install with no plugins/sites yet. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun MobileOnboardingSheet(
    onDismiss: () -> Unit,
    onGoPlugins: () -> Unit,
    onGoBackup: () -> Unit,
) {
    val c = IdjThemeColors
    val items = remember {
        listOf(
            Triple(Icons.Rounded.Add, "零内置纯净空壳", "不内置任何第三方源，支持导入 .idjplugin 沙箱插件、订阅链接与苹果 CMS 采集站。"),
            Triple(Icons.Rounded.Refresh, "与 PC / iOS 100% 备份互通", "支持导出或导入 .idjbackup 备份与 WebDAV 双向同步，一键复刻片源、进度与音乐库。"),
            Triple(Icons.Rounded.DragHandle, "频道拖动排序与收起", "点击首页右上角「频道」，长按行或直接按住右侧 ≡ 拖动排序、收起不常用频道。"),
            Triple(Icons.Rounded.Tune, "全局播放偏好与影音体验", "可在设置中固定默认倍速与弹幕外观，同时畅享漫画、小说与译梦聚合音乐。"),
        )
    }
    GlassBottomSheet(onDismiss, title = "欢迎使用 i短剧", doneText = "跳过", scroll = true) {
        Column(
            Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                "几步接入你的插件订阅，或直接导入 PC / 手机端备份文件即可开始追剧听歌。",
                color = c.secondary,
                fontSize = 13.5.sp,
                lineHeight = 20.sp,
            )
            items.forEach { (icon, title, detail) ->
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(c.surface)
                        .border(0.75.dp, c.hairline, RoundedCornerShape(14.dp))
                        .padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Box(
                        Modifier.size(34.dp).clip(RoundedCornerShape(10.dp)).background(c.accentSoft),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(icon, null, tint = c.accent, modifier = Modifier.size(18.dp))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(title, color = c.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                        Text(detail, color = c.secondary, fontSize = 12.5.sp, lineHeight = 18.sp)
                    }
                }
            }
            Spacer(Modifier.height(4.dp))
            GlassButton("去导入插件 / 订阅", Modifier.fillMaxWidth()) { onGoPlugins() }
            Row(
                Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .clip(CircleShape)
                    .background(c.surface)
                    .border(0.75.dp, c.hairline, CircleShape)
                    .pressClick(label = "从备份还原") { onGoBackup() },
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Rounded.Download, null, tint = c.text, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text("从 PC / 手机备份还原 (.idjbackup)", color = c.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            }
            Row(
                Modifier
                    .fillMaxWidth()
                    .pressClick(label = "先自己逛逛") { onDismiss() }
                    .padding(vertical = 8.dp),
                horizontalArrangement = Arrangement.Center,
            ) {
                Text("先自己逛逛", color = c.secondary, fontSize = 13.5.sp)
            }
        }
    }
}

/** iOS AI剧: 红果 AI剧 | 黄果 AI 站 (the latter only behind the adult gate). */
@Composable
private fun AiPage(onOpen: (String) -> Unit) {
    if (!IdjApp.instance.cms.adultUnlocked) { FeedPage(HomeSource.ai, onOpen); return }
    val aiTabs = remember { listOf("红果 AI剧", "黄果 AI 站") }
    val sel = (HomeSubSel.map[HomeSource.ai.label] ?: 0).coerceIn(0, 1)
    val metrics = LocalLayoutMetrics.current
    val reduceMotion = LocalReduceMotion.current
    Column(Modifier.fillMaxSize()) {
        ContinuityCapsuleTabs(
            items = aiTabs,
            selected = aiTabs[sel],
            label = { it },
            onSelect = { HomeSubSel.map[HomeSource.ai.label] = aiTabs.indexOf(it) },
            modifier = Modifier.padding(horizontal = metrics.pagePadding).padding(bottom = 12.dp),
        )
        AnimatedContent(
            targetState = sel,
            modifier = Modifier.weight(1f),
            transitionSpec = {
                val dir = (targetState - initialState).coerceIn(-1, 1)
                Motion.tabEnter(dir, reduceMotion) togetherWith Motion.tabExit(dir, reduceMotion)
            },
            label = "aiSubTab",
        ) { activeIdx ->
            if (activeIdx == 1) app.iduanju.huangguo.HuangguoFeedPage(onOpen, aiOnly = true)
            else FeedPage(HomeSource.ai, onOpen)
        }
    }
}

/** 「筛选」 and the channel chevron open the same 频道 sheet. */
private val HomeChannelSheetOpen = mutableStateOf(false)

/** Sub-tab chosen from the 频道 sheet, per home page label. */
object HomeSubSel { val map = androidx.compose.runtime.mutableStateMapOf<String, Int>() }
/** One-shot request from another tab (我的 → Telegram 频道 / 漫画) to show a home source page. */
object HomeJump { var label by androidx.compose.runtime.mutableStateOf<String?>(null) }

private enum class HomeChannelBucket(val label: String) {
    SHORTDRAMA("短剧插件"),
    VIDEO("长视频插件"),
    CMS("采集站"),
    BUILTIN("内置与功能"),
    OTHER("其他片源"),
}

private fun homeBucketOf(item: HomePageRef): HomeChannelBucket = when (item.kind) {
    HomePageKind.CMS -> HomeChannelBucket.CMS
    HomePageKind.PLUGIN -> when ((item.target as? PluginStore.Installed)?.type) {
        "shortdrama" -> HomeChannelBucket.SHORTDRAMA
        "video" -> HomeChannelBucket.VIDEO
        else -> HomeChannelBucket.OTHER
    }
    HomePageKind.BUILTIN, HomePageKind.FEATURE -> HomeChannelBucket.BUILTIN
}

private fun homeBucketIcon(b: HomeChannelBucket): ImageVector = when (b) {
    HomeChannelBucket.SHORTDRAMA -> Icons.Outlined.Bolt
    HomeChannelBucket.VIDEO -> Icons.Outlined.Movie
    HomeChannelBucket.CMS -> Icons.Outlined.Dns
    HomeChannelBucket.BUILTIN -> Icons.Outlined.Widgets
    HomeChannelBucket.OTHER -> Icons.Outlined.Extension
}

private fun homeBucketTint(c: app.iduanju.ui.theme.IdjColors, b: HomeChannelBucket): Color = when (b) {
    HomeChannelBucket.SHORTDRAMA -> c.accent
    HomeChannelBucket.VIDEO -> if (c.dark) Color(0xFF60A5FA) else Color(0xFF2563EB)
    HomeChannelBucket.CMS -> c.accentWarm
    HomeChannelBucket.BUILTIN -> c.ok
    HomeChannelBucket.OTHER -> if (c.dark) Color(0xFFA78BFA) else Color(0xFF7C3AED)
}

/** Scheme B Channel-Folded Workbench for Home Tab Management: 3-card overview + collapsible type buckets + focused top-bar reorder. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun ChannelSheet(
    allItems: List<HomePageRef>,
    visibleItems: List<HomePageRef>,
    currentKey: String,
    onDismiss: () -> Unit,
    onPickKey: (String, Int?) -> Unit,
) {
    val c = IdjThemeColors
    val settings = IdjApp.instance.settings
    var manageMode by remember { mutableStateOf(false) }
    var search by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf("全部") } // 全部 | 首页显示 | 已收起
    val collapsedBuckets = remember { mutableStateListOf<HomeChannelBucket>() }
    val autoCollapsedBuckets = remember { mutableStateListOf<HomeChannelBucket>() }
    var featuresExpanded by remember { mutableStateOf(false) }

    val hiddenItems = remember(allItems, settings.homeHidden) { allItems.filter { settings.isHiddenOnHome(it.key) } }
    val importedItems = remember(allItems) { allItems.filter { it.kind.isImported } }
    val importedVisibleCount = remember(importedItems, settings.homeHidden) { importedItems.count { !settings.isHiddenOnHome(it.key) } }

    val q = search.trim()
    fun matches(item: HomePageRef): Boolean {
        val bk = homeBucketOf(item)
        if (q.isNotEmpty() && !item.label.contains(q, true) && !item.kind.label.contains(q, true) && !bk.label.contains(q, true)) {
            return false
        }
        return when (filter) {
            "首页显示" -> !settings.isHiddenOnHome(item.key)
            "已收起" -> settings.isHiddenOnHome(item.key)
            else -> true
        }
    }

    val filteredAll = remember(allItems, q, filter, settings.homeHidden) { allItems.filter(::matches) }
    val filteredVisible = remember(visibleItems, q, settings.homeHidden) {
        visibleItems.filter { item ->
            val bk = homeBucketOf(item)
            q.isEmpty() || item.label.contains(q, true) || item.kind.label.contains(q, true) || bk.label.contains(q, true)
        }
    }
    val grouped = remember(filteredAll) { filteredAll.groupBy(::homeBucketOf) }
    val activeBuckets = remember(grouped) { HomeChannelBucket.entries.filter { !grouped[it].isNullOrEmpty() } }

    LaunchedEffect(activeBuckets, allItems.size) {
        for (bk in activeBuckets) {
            if ((grouped[bk]?.size ?: 0) > 8 && bk !in autoCollapsedBuckets) {
                autoCollapsedBuckets.add(bk)
                if (bk !in collapsedBuckets) collapsedBuckets.add(bk)
            }
        }
    }

    GlassBottomSheet(onDismiss, title = "频道管理", doneText = "完成", scroll = true) {
        Column(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            ChannelOverviewStrip(
                visibleCount = visibleItems.size,
                totalCount = allItems.size,
                hiddenCount = hiddenItems.size,
                importedVisibleCount = importedVisibleCount,
                importedTotalCount = importedItems.size,
                manageMode = manageMode,
                filter = filter,
                onTapVisible = {
                    manageMode = false
                    filter = if (filter == "首页显示") "全部" else "首页显示"
                },
                onTapHidden = {
                    manageMode = false
                    filter = if (filter == "已收起") "全部" else "已收起"
                },
                onTapImported = { manageMode = !manageMode },
            )

            ContinuityCapsuleTabs(
                items = listOf(false, true),
                selected = manageMode,
                label = { if (it) "顶栏排序 (${visibleItems.size})" else "频道工作台 (${allItems.size})" },
                onSelect = { manageMode = it },
            )

            GlassSearchField(search, { search = it }, Modifier.fillMaxWidth(), placeholder = "搜索频道、片源或分组…")

            if (!manageMode) {
                ChannelWorkbenchBody(
                    allItems = allItems,
                    visibleItems = visibleItems,
                    hiddenItems = hiddenItems,
                    grouped = grouped,
                    activeBuckets = activeBuckets,
                    currentKey = currentKey,
                    q = q,
                    filter = filter,
                    onFilterChange = { filter = it },
                    onResetFilter = { search = ""; filter = "全部" },
                    collapsedBuckets = collapsedBuckets,
                    featuresExpanded = featuresExpanded,
                    onToggleFeaturesExpanded = { featuresExpanded = !featuresExpanded },
                    onPickKey = { key, sub ->
                        if (settings.isHiddenOnHome(key)) settings.setHomeHidden(key, false)
                        onPickKey(key, sub)
                    },
                    onPinToTop = { key ->
                        val next = visibleItems.map { it.key }.toMutableList()
                        next.remove(key)
                        next.add(0, key)
                        settings.updateHomeOrder(next)
                    },
                )
            } else {
                ChannelOrderBody(
                    visibleItems = visibleItems,
                    filteredVisible = filteredVisible,
                    hiddenItems = hiddenItems,
                    importedItems = importedItems,
                    onJumpToHiddenWorkbench = {
                        manageMode = false
                        filter = "已收起"
                    },
                )
            }
        }
    }
}

@Composable
private fun ChannelOverviewStrip(
    visibleCount: Int,
    totalCount: Int,
    hiddenCount: Int,
    importedVisibleCount: Int,
    importedTotalCount: Int,
    manageMode: Boolean,
    filter: String,
    onTapVisible: () -> Unit,
    onTapHidden: () -> Unit,
    onTapImported: () -> Unit,
) {
    val c = IdjThemeColors
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        ChannelStatTile(
            modifier = Modifier.weight(1f),
            label = "首页显示",
            value = "$visibleCount",
            suffix = "/$totalCount",
            dotColor = if (visibleCount > 0) c.ok else c.tertiary,
            active = !manageMode && filter == "首页显示",
            onClick = onTapVisible,
        )
        ChannelStatTile(
            modifier = Modifier.weight(1f),
            label = "已收起",
            value = "$hiddenCount",
            suffix = "",
            dotColor = if (hiddenCount > 0) c.accentWarm else c.tertiary,
            valueColor = if (hiddenCount > 0) c.accentWarm else c.text,
            active = !manageMode && filter == "已收起",
            onClick = onTapHidden,
        )
        ChannelStatTile(
            modifier = Modifier.weight(1f),
            label = "导入片源",
            value = "$importedVisibleCount",
            suffix = "/$importedTotalCount",
            dotColor = if (importedTotalCount > 0) c.accent else c.tertiary,
            active = manageMode,
            onClick = onTapImported,
        )
    }
}

@Composable
private fun ChannelStatTile(
    modifier: Modifier,
    label: String,
    value: String,
    suffix: String,
    dotColor: Color,
    valueColor: Color = IdjThemeColors.text,
    active: Boolean,
    onClick: () -> Unit,
) {
    val c = IdjThemeColors
    val shape = RoundedCornerShape(14.dp)
    Column(
        modifier
            .clip(shape)
            .background(if (active) c.accentSoft else c.card)
            .border(0.8.dp, if (active) c.accentLine else c.cardBorder, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
            Text(label, color = c.secondary, fontSize = 11.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Row(verticalAlignment = Alignment.Bottom) {
            Text(value, color = valueColor, fontSize = 17.sp, fontWeight = FontWeight.ExtraBold, fontFamily = FontFamily.Monospace)
            if (suffix.isNotEmpty()) {
                Text(suffix, color = c.secondary, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, modifier = Modifier.padding(bottom = 1.dp))
            }
        }
    }
}

@Composable
private fun ChannelWorkbenchBody(
    allItems: List<HomePageRef>,
    visibleItems: List<HomePageRef>,
    hiddenItems: List<HomePageRef>,
    grouped: Map<HomeChannelBucket, List<HomePageRef>>,
    activeBuckets: List<HomeChannelBucket>,
    currentKey: String,
    q: String,
    filter: String,
    onFilterChange: (String) -> Unit,
    onResetFilter: () -> Unit,
    collapsedBuckets: MutableList<HomeChannelBucket>,
    featuresExpanded: Boolean,
    onToggleFeaturesExpanded: () -> Unit,
    onPickKey: (String, Int?) -> Unit,
    onPinToTop: (String) -> Unit,
) {
    val c = IdjThemeColors
    val settings = IdjApp.instance.settings
    val autoExpand = q.isNotEmpty() || filter != "全部"
    val anyCollapsed = activeBuckets.any { it in collapsedBuckets }
    val firstVisibleKey = visibleItems.firstOrNull()?.key

    // Status filter chips + expand/collapse all
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            ToneChip("全部", filter == "全部", neutral = true, small = true, count = allItems.size) { onFilterChange("全部") }
            ToneChip("首页显示", filter == "首页显示", small = true, count = visibleItems.size) { onFilterChange("首页显示") }
            if (hiddenItems.isNotEmpty() || filter == "已收起") {
                ToneChip("已收起", filter == "已收起", small = true, count = hiddenItems.size) { onFilterChange("已收起") }
            }
        }
        if (activeBuckets.isNotEmpty() && !autoExpand) {
            Box(
                Modifier.clip(CircleShape).background(c.card).border(0.8.dp, c.cardBorder, CircleShape)
                    .clickable {
                        if (anyCollapsed) collapsedBuckets.clear()
                        else { collapsedBuckets.clear(); collapsedBuckets.addAll(activeBuckets) }
                    }
                    .padding(horizontal = 9.dp, vertical = 5.dp),
            ) {
                Text(if (anyCollapsed) "全展开" else "全收起", color = c.secondary, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }

    if (activeBuckets.isEmpty()) {
        Column(
            Modifier.fillMaxWidth().dsCard(16.dp).padding(vertical = 26.dp, horizontal = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.Outlined.FilterAltOff, null, tint = c.tertiary, modifier = Modifier.size(24.dp))
            Text("没有匹配的频道或片源", color = c.secondary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            PillButton("重置筛选", small = true, height = 32.dp, onClick = onResetFilter)
        }
    } else {
        // Folder quick grouping strip inside ChannelWorkbench
        var wbEditingFolder by remember { mutableStateOf<app.iduanju.data.HomeFolder?>(null) }
        var wbCreating by remember { mutableStateOf(false) }
        Column(Modifier.fillMaxWidth().dsCard(16.dp).padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Folder, null, tint = c.accent, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text("顶栏文件夹分组", color = c.text, fontSize = 14.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                Box(
                    Modifier.clip(CircleShape).background(c.card).border(0.8.dp, c.cardBorder, CircleShape)
                        .clickable {
                            val shorts = allItems.filter { homeBucketOf(it) == HomeChannelBucket.SHORTDRAMA }.map { it.key }
                            val videos = allItems.filter { homeBucketOf(it) == HomeChannelBucket.VIDEO }.map { it.key }
                            val cms = allItems.filter { homeBucketOf(it) == HomeChannelBucket.CMS }.map { it.key }
                            if (shorts.size >= 2) settings.createFolder("短剧", "bolt", shorts)
                            if (videos.size >= 2) settings.createFolder("影视", "film", videos)
                            if (cms.size >= 2) settings.createFolder("采集站", "server", cms)
                        }
                        .padding(horizontal = 9.dp, vertical = 4.dp),
                ) {
                    Text("按类型一键建组", color = c.secondary, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold)
                }
                Spacer(Modifier.width(6.dp))
                Box(
                    Modifier.clip(CircleShape).background(c.accent).clickable { wbCreating = true }.padding(horizontal = 10.dp, vertical = 4.dp),
                ) {
                    Text("+ 新建组", color = c.onAccent, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                }
            }
            if (settings.homeFolders.isEmpty()) {
                Text("长按首页顶栏任意标签即可加入文件夹、修改短别名或停用片源。", color = c.tertiary, fontSize = 12.sp)
            } else {
                LazyRow(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                    items(settings.homeFolders, key = { it.id }) { f ->
                        Row(
                            Modifier.clip(CircleShape).background(c.card).border(0.8.dp, c.cardBorder, CircleShape)
                                .clickable { wbEditingFolder = f }.padding(horizontal = 11.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(folderIconVector(f.icon, f.locked), null, tint = c.accent, modifier = Modifier.size(13.dp))
                            Spacer(Modifier.width(5.dp))
                            Text(f.name, color = c.text, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.width(4.dp))
                            Text("${f.sourceKeys.size}", color = c.secondary, fontSize = 11.sp, fontFamily = FontFamily.Monospace)
                        }
                    }
                }
            }
        }
        wbEditingFolder?.let { ef ->
            HomeFolderEditorDialog(
                initialFolder = ef,
                allSources = allItems,
                onDismiss = { wbEditingFolder = null },
                onSave = { settings.updateFolder(it); wbEditingFolder = null },
                onDissolve = { settings.dissolveFolder(ef.id); wbEditingFolder = null },
            )
        }
        if (wbCreating) {
            HomeFolderEditorDialog(
                initialFolder = null,
                allSources = allItems,
                onDismiss = { wbCreating = false },
                onSave = { settings.createFolder(it.name, it.icon, it.sourceKeys, it.locked); wbCreating = false },
            )
        }
        activeBuckets.forEach { bk ->
            val items = grouped[bk].orEmpty()
            val isCollapsed = !autoExpand && bk in collapsedBuckets
            val shownCount = items.count { !settings.isHiddenOnHome(it.key) }
            val hideableKeys = items.filter { it.canHideFromHome }.map { it.key }
            val tint = homeBucketTint(c, bk)

            Column(Modifier.fillMaxWidth().dsCard(16.dp)) {
                // Bucket Header
                Row(
                    Modifier.fillMaxWidth()
                        .clickable {
                            if (!autoExpand) {
                                if (isCollapsed) collapsedBuckets.remove(bk) else collapsedBuckets.add(bk)
                            }
                        }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        if (isCollapsed) Icons.AutoMirrored.Filled.KeyboardArrowRight else Icons.Outlined.ExpandMore,
                        null,
                        tint = c.secondary,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Box(Modifier.size(26.dp).clip(RoundedCornerShape(8.dp)).background(tint.copy(alpha = 0.16f)), contentAlignment = Alignment.Center) {
                        Icon(homeBucketIcon(bk), null, tint = tint, modifier = Modifier.size(15.dp))
                    }
                    Spacer(Modifier.width(9.dp))
                    Text(bk.label, color = c.text, fontSize = 14.5.sp, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.width(7.dp))
                    Text(
                        "$shownCount/${items.size}",
                        color = c.secondary,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        fontFamily = FontFamily.Monospace,
                        modifier = Modifier.clip(CircleShape).background(c.glass).padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                    Spacer(Modifier.weight(1f))
                    if (hideableKeys.isNotEmpty()) {
                        val targetHide = shownCount > 0
                        Text(
                            if (targetHide) "全收起" else "全放回",
                            color = if (targetHide) c.secondary else tint,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.clip(CircleShape)
                                .background(if (targetHide) c.glass else tint.copy(alpha = 0.15f))
                                .clickable { settings.setHomeHiddenBatch(hideableKeys, targetHide) }
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                    }
                }

                if (!isCollapsed) {
                    items.forEach { item ->
                        Hairline(Modifier.padding(start = 38.dp))
                        val isHidden = settings.isHiddenOnHome(item.key)
                        val isCurrent = item.key == currentKey
                        val dotColor = when {
                            isCurrent -> c.accent
                            isHidden -> c.tertiary
                            else -> c.ok
                        }
                        Row(
                            Modifier.fillMaxWidth().padding(start = 12.dp, end = 10.dp, top = 4.dp, bottom = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(
                                Modifier.weight(1f).heightIn(min = 40.dp).clickable { onPickKey(item.key, null) },
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Box(Modifier.size(7.dp).clip(CircleShape).background(dotColor))
                                Text(
                                    item.label,
                                    color = if (isCurrent) c.accent else if (isHidden) c.secondary else c.text,
                                    fontSize = 14.5.sp,
                                    fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                if (isCurrent) {
                                    Text(
                                        "当前",
                                        color = c.accent,
                                        fontSize = 10.5.sp,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.clip(CircleShape).background(c.accentSoft).padding(horizontal = 6.dp, vertical = 2.dp),
                                    )
                                } else if (isHidden) {
                                    DSTag("已收起")
                                }
                            }
                            if (!isHidden && item.key != firstVisibleKey && visibleItems.size > 1) {
                                Box(
                                    Modifier.size(30.dp).clip(CircleShape).background(c.glass)
                                        .clickable { onPinToTop(item.key) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.Rounded.VerticalAlignTop, "置顶 ${item.label}", tint = c.secondary, modifier = Modifier.size(15.dp))
                                }
                                Spacer(Modifier.width(6.dp))
                            }
                            if (item.canHideFromHome) {
                                GlassSwitch(!isHidden, { show -> settings.setHomeHidden(item.key, !show) }, label = "首页显示 ${item.label}")
                            }
                        }
                    }
                }
            }
        }
    }

    // Built-in multi-sub quick jump sections
    if (q.isEmpty() && (filter == "全部" || filter == "首页显示")) {
        visibleItems.forEach { page ->
            val p = page.target as? HomeSource ?: return@forEach
            val subs: List<String> = when (p) {
                HomeSource.huangguo -> listOf("视频站", "App 源")
                HomeSource.ai -> p.subs().map { it.subLabel } + if (IdjApp.instance.cms.adultUnlocked) listOf("黄果 AI 站") else emptyList()
                HomeSource.hongguo -> p.subs().map { it.subLabel }
                else -> emptyList()
            }
            if (subs.size <= 1) return@forEach
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("${page.label} · 板块", color = c.secondary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() })
                subs.chunked(3).forEach { row ->
                    Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        row.forEach { t ->
                            val si = subs.indexOf(t)
                            val on = page.key == currentKey && (HomeSubSel.map[page.label] ?: 0) == si
                            SheetTile(t, on, Modifier.weight(1f).fillMaxHeight()) { onPickKey(page.key, if (p != HomeSource.huangguo) si else null) }
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
    }

    // Collapsible feature & navigation switches
    val enabledFeatureCount = listOf(
        settings.showChannelsTab, settings.showMangaTab, settings.showNovelTab,
        settings.showMusicTab, settings.showTVBoxTab, settings.enableCMS,
    ).count { it }
    Column(Modifier.fillMaxWidth().dsCard(16.dp)) {
        Row(
            Modifier.fillMaxWidth().clickable(onClick = onToggleFeaturesExpanded).padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                if (featuresExpanded) Icons.Outlined.ExpandMore else Icons.AutoMirrored.Filled.KeyboardArrowRight,
                null,
                tint = c.secondary,
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.width(6.dp))
            Box(Modifier.size(26.dp).clip(RoundedCornerShape(8.dp)).background(c.glass), contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Tune, null, tint = c.secondary, modifier = Modifier.size(15.dp))
            }
            Spacer(Modifier.width(9.dp))
            Text("功能频道与导航开关", color = c.text, fontSize = 14.5.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.width(7.dp))
            Text(
                "$enabledFeatureCount/6",
                color = c.secondary,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                fontFamily = FontFamily.Monospace,
                modifier = Modifier.clip(CircleShape).background(c.glass).padding(horizontal = 7.dp, vertical = 2.dp),
            )
        }
        if (featuresExpanded) {
            Hairline(Modifier.padding(start = 12.dp))
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SheetTile("频道", settings.showChannelsTab, Modifier.weight(1f).fillMaxHeight()) { settings.updateShowChannelsTab(!settings.showChannelsTab) }
                    SheetTile("漫画", settings.showMangaTab, Modifier.weight(1f).fillMaxHeight()) { settings.updateShowMangaTab(!settings.showMangaTab) }
                    SheetTile("底部小说", settings.showNovelTab, Modifier.weight(1f).fillMaxHeight()) { settings.updateShowNovelTab(!settings.showNovelTab) }
                }
                Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SheetTile("底部音乐", settings.showMusicTab, Modifier.weight(1f).fillMaxHeight()) { settings.updateShowMusicTab(!settings.showMusicTab) }
                    SheetTile("底部 TVBox", settings.showTVBoxTab, Modifier.weight(1f).fillMaxHeight()) { settings.updateShowTVBoxTab(!settings.showTVBoxTab) }
                    SheetTile("苹果 CMS", settings.enableCMS, Modifier.weight(1f).fillMaxHeight()) { settings.updateEnableCMS(!settings.enableCMS) }
                }
            }
        }
    }
}

@Composable
private fun ChannelOrderBody(
    visibleItems: List<HomePageRef>,
    filteredVisible: List<HomePageRef>,
    hiddenItems: List<HomePageRef>,
    importedItems: List<HomePageRef>,
    onJumpToHiddenWorkbench: () -> Unit,
) {
    val c = IdjThemeColors
    val settings = IdjApp.instance.settings

    if (importedItems.isNotEmpty() || settings.homeOrder.isNotEmpty() || hiddenItems.isNotEmpty()) {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (importedItems.isNotEmpty()) {
                val allImportedHidden = importedItems.all { settings.isHiddenOnHome(it.key) }
                SheetTile(if (allImportedHidden) "展开导入源" else "仅保留内置", !allImportedHidden, Modifier.weight(1f).fillMaxHeight()) {
                    settings.setHomeHiddenBatch(importedItems.map { it.key }, !allImportedHidden)
                }
            }
            if (hiddenItems.isNotEmpty()) {
                SheetTile("全部放回", false, Modifier.weight(1f).fillMaxHeight()) { settings.clearHomeHidden() }
            }
            if (settings.homeOrder.isNotEmpty()) {
                SheetTile("默认顺序", false, Modifier.weight(1f).fillMaxHeight()) { settings.resetHomeOrder() }
            }
        }
    }

    if (filteredVisible.isNotEmpty()) {
        var draggingKey by remember { mutableStateOf<String?>(null) }
        var dragOffsetY by remember { mutableFloatStateOf(0f) }
        val latestVisible by rememberUpdatedState(visibleItems)
        val latestFiltered by rememberUpdatedState(filteredVisible)
        val rowHeightPx = with(LocalDensity.current) { 52.dp.toPx() }
        val haptic = LocalHapticFeedback.current

        fun onDragDelta(itemKey: String, dy: Float) {
            dragOffsetY += dy
            val filt = latestFiltered
            val curFiltIdx = filt.indexOfFirst { it.key == itemKey }
            if (curFiltIdx < 0) return
            val targetFiltIdx = when {
                dragOffsetY > rowHeightPx * 0.52f && curFiltIdx + 1 < filt.size -> curFiltIdx + 1
                dragOffsetY < -rowHeightPx * 0.52f && curFiltIdx - 1 >= 0 -> curFiltIdx - 1
                else -> -1
            }
            if (targetFiltIdx >= 0) {
                val full = latestVisible
                val fromFull = full.indexOfFirst { it.key == itemKey }
                val toFull = full.indexOfFirst { it.key == filt[targetFiltIdx].key }
                if (fromFull >= 0 && toFull >= 0) {
                    val next = full.toMutableList()
                    val tmp = next[fromFull]; next[fromFull] = next[toFull]; next[toFull] = tmp
                    settings.updateHomeOrder(next.map { it.key })
                    dragOffsetY += if (targetFiltIdx > curFiltIdx) -rowHeightPx else rowHeightPx
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                }
            }
        }

        DisposableEffect(Unit) { onDispose { draggingKey = null; dragOffsetY = 0f } }

        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Text("首页顶栏顺序（${filteredVisible.size}）", color = c.secondary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Text("拖动右侧 ≡ 或长按整行排序", color = c.tertiary, fontSize = 11.5.sp)
            }
            Column(Modifier.fillMaxWidth().dsCard(16.dp)) {
                filteredVisible.forEachIndexed { idx, item ->
                    key(item.key) {
                        val isDragging = draggingKey == item.key
                        Box(
                            Modifier.fillMaxWidth().height(52.dp)
                                .zIndex(if (isDragging) 10f else 0f)
                                .graphicsLayer {
                                    translationY = if (isDragging) dragOffsetY else 0f
                                    scaleX = if (isDragging) 1.02f else 1f
                                    scaleY = if (isDragging) 1.02f else 1f
                                }
                                .then(
                                    if (isDragging) Modifier.shadow(12.dp, RoundedCornerShape(14.dp)).clip(RoundedCornerShape(14.dp))
                                        .background(c.card).border(1.5.dp, c.accent, RoundedCornerShape(14.dp))
                                    else Modifier,
                                )
                                .pointerInput(item.key) {
                                    detectDragGesturesAfterLongPress(
                                        onDragStart = { draggingKey = item.key; dragOffsetY = 0f; haptic.performHapticFeedback(HapticFeedbackType.LongPress) },
                                        onDrag = { change, dragAmount -> change.consume(); onDragDelta(item.key, dragAmount.y) },
                                        onDragEnd = { draggingKey = null; dragOffsetY = 0f },
                                        onDragCancel = { draggingKey = null; dragOffsetY = 0f },
                                    )
                                },
                        ) {
                            Row(
                                Modifier.fillMaxSize().padding(start = 12.dp, end = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    "${idx + 1}",
                                    color = if (isDragging || idx == 0) c.accent else c.tertiary,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    fontFamily = FontFamily.Monospace,
                                    modifier = Modifier.width(24.dp),
                                    textAlign = TextAlign.Center,
                                )
                                Text(
                                    item.label,
                                    color = if (isDragging) c.accent else c.text,
                                    fontSize = 15.sp,
                                    fontWeight = if (isDragging) FontWeight.Bold else FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                if (item.kind.isImported) DSTag(item.kind.label)
                                if (item.canHideFromHome) {
                                    Box(
                                        Modifier.size(34.dp).clip(CircleShape)
                                            .pressClick(0.92f, label = "从首页收起 ${item.label}") { settings.setHomeHidden(item.key, true) },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(Icons.Rounded.VisibilityOff, "从首页收起 ${item.label}", tint = c.secondary, modifier = Modifier.size(17.dp))
                                    }
                                }
                                Box(
                                    Modifier.size(40.dp, 52.dp).pointerInput(item.key) {
                                        detectVerticalDragGestures(
                                            onDragStart = { draggingKey = item.key; dragOffsetY = 0f; haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove) },
                                            onVerticalDrag = { change, dragAmount -> change.consume(); onDragDelta(item.key, dragAmount) },
                                            onDragEnd = { draggingKey = null; dragOffsetY = 0f },
                                            onDragCancel = { draggingKey = null; dragOffsetY = 0f },
                                        )
                                    },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.Rounded.DragHandle, "拖动排序 ${item.label}", tint = if (isDragging) c.accent else c.tertiary, modifier = Modifier.size(20.dp))
                                }
                            }
                            if (!isDragging && idx < filteredVisible.lastIndex) {
                                Hairline(Modifier.align(Alignment.BottomCenter).padding(start = 40.dp))
                            }
                        }
                    }
                }
            }
        }
    } else {
        Text("当前筛选下没有首页显示的频道", color = c.tertiary, fontSize = 13.5.sp, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(vertical = 22.dp))
    }

    if (hiddenItems.isNotEmpty()) {
        Row(
            Modifier.fillMaxWidth().dsCard(14.dp).clickable(onClick = onJumpToHiddenWorkbench).padding(horizontal = 13.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.Rounded.VisibilityOff, null, tint = c.secondary, modifier = Modifier.size(15.dp))
            Text("另有 ${hiddenItems.size} 个已收起（搜索仍可用），去工作台按分类管理", color = c.secondary, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = c.tertiary, modifier = Modifier.size(18.dp))
        }
    }
}

/** Plain well on the sheet glass (iOS: glass fill, accent 14 % when selected, r10). */
@Composable
private fun SheetTile(text: String, on: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = IdjThemeColors
    Box(modifier.pressClick(0.97f, onClick = onClick).clip(RoundedCornerShape(12.dp))
        .background(if (on) c.text else c.glass)
        .border(0.9.dp, if (on) c.accent.copy(alpha = 0.55f) else c.hairline, RoundedCornerShape(12.dp))
        .semantics { selected = on }.heightIn(min = 44.dp).padding(horizontal = 6.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
        Text(text, color = if (on) c.bg else c.text, fontSize = 14.5.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Medium,
            textAlign = TextAlign.Center, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/** Mixed Top-Bar supporting standalone tabs + Telegram-style Folder tabs + long-press context menus. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ChannelBar(
    entries: List<HomeTopEntry>,
    activeKey: String,
    onSelectSource: (HomePageRef) -> Unit,
    onSelectFolder: (app.iduanju.data.HomeFolder, List<HomePageRef>) -> Unit,
    onEditFolder: (app.iduanju.data.HomeFolder) -> Unit,
    onNewFolderWithSource: (String) -> Unit,
    onRenameSource: (HomePageRef) -> Unit,
    onSearchFolder: (String) -> Unit,
    onToast: (String) -> Unit,
) {
    val c = IdjThemeColors
    val app = IdjApp.instance
    val settings = app.settings
    val haptic = LocalHapticFeedback.current
    val state = rememberLazyListState()
    val visibleTokens = remember(entries) { entries.map { it.token } }
    val activeIdx = remember(entries, activeKey, settings.unlockedFolderIds) {
        entries.indexOfFirst { e ->
            when (e) {
                is HomeTopEntry.Source -> e.page.key == activeKey
                is HomeTopEntry.Folder -> (!e.folder.locked || e.folder.id in settings.unlockedFolderIds) && e.members.any { it.key == activeKey }
            }
        }.coerceAtLeast(0)
    }
    LaunchedEffect(activeIdx) {
        val info = state.layoutInfo
        val item = info.visibleItemsInfo.firstOrNull { it.index == activeIdx }
        if (item != null) {
            val center = (info.viewportEndOffset - info.viewportStartOffset) / 2
            state.animateScrollBy((item.offset + item.size / 2 - center).toFloat(), DS.select())
        } else if (entries.isNotEmpty()) state.animateScrollToItem(activeIdx)
    }

    var menuToken by remember { mutableStateOf<String?>(null) }
    var subFolderExpanded by remember { mutableStateOf(false) }

    LazyRow(
        state = state,
        modifier = Modifier.fillMaxWidth().padding(bottom = 10.dp).fadeEnd(0.92f),
        contentPadding = PaddingValues(start = 20.dp, end = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(20.dp),
        verticalAlignment = Alignment.Bottom,
    ) {
        itemsIndexed(entries, key = { _, e -> e.token }, contentType = { _, _ -> "channel" }) { i, entry ->
            val on = i == activeIdx
            Box {
                when (entry) {
                    is HomeTopEntry.Source -> {
                        ChannelTab(
                            label = entry.page.label,
                            on = on,
                            onClick = { onSelectSource(entry.page) },
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                subFolderExpanded = false
                                menuToken = entry.token
                            },
                        )
                        DropdownMenu(
                            expanded = menuToken == entry.token,
                            onDismissRequest = { menuToken = null },
                        ) {
                            DropdownMenuItem(
                                text = { Text("置顶到最前") },
                                leadingIcon = { Icon(Icons.Outlined.PushPin, null, modifier = Modifier.size(18.dp)) },
                                onClick = {
                                    menuToken = null
                                    settings.pinTopBarToken(entry.token, visibleTokens)
                                    onToast("已置顶「${entry.page.label}」")
                                },
                            )
                            if (entry.page.canHideFromHome) {
                                DropdownMenuItem(
                                    text = { Text(if (subFolderExpanded) "加入文件夹 ▾" else "加入文件夹 ▸") },
                                    leadingIcon = { Icon(Icons.Outlined.Folder, null, tint = c.accent, modifier = Modifier.size(18.dp)) },
                                    onClick = { subFolderExpanded = !subFolderExpanded },
                                )
                                if (subFolderExpanded) {
                                    settings.homeFolders.forEach { f ->
                                        DropdownMenuItem(
                                            text = { Text("   ↳ ${f.name} (${f.sourceKeys.size})") },
                                            onClick = {
                                                menuToken = null
                                                settings.moveSourceToFolder(entry.page.key, f.id)
                                                onToast("已移入「${f.name}」")
                                            },
                                        )
                                    }
                                    DropdownMenuItem(
                                        text = { Text("   + 新建文件夹并移入…", color = c.accent, fontWeight = FontWeight.SemiBold) },
                                        onClick = {
                                            menuToken = null
                                            onNewFolderWithSource(entry.page.key)
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text("修改显示别名") },
                                    leadingIcon = { Icon(Icons.Outlined.Edit, null, modifier = Modifier.size(18.dp)) },
                                    onClick = { menuToken = null; onRenameSource(entry.page) },
                                )
                                if (entries.size > 1) {
                                    DropdownMenuItem(
                                        text = { Text("仅从顶栏收起") },
                                        leadingIcon = { Icon(Icons.Rounded.VisibilityOff, null, modifier = Modifier.size(18.dp)) },
                                        onClick = {
                                            menuToken = null
                                            settings.setHomeHidden(entry.page.key, true)
                                            onToast("已从顶栏收起「${entry.page.label}」（搜索仍可用）")
                                        },
                                    )
                                }
                                HorizontalDivider()
                                when (entry.page.target) {
                                    HomeSource.channels -> DropdownMenuItem(
                                        text = { Text("关闭「频道」入口", color = c.danger) },
                                        leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                        onClick = { menuToken = null; settings.updateShowChannelsTab(false); onToast("已关闭「频道」入口") },
                                    )
                                    HomeSource.manga -> DropdownMenuItem(
                                        text = { Text("关闭「漫画」入口", color = c.danger) },
                                        leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                        onClick = { menuToken = null; settings.updateShowMangaTab(false); onToast("已关闭「漫画」入口") },
                                    )
                                    HomeSource.novel -> DropdownMenuItem(
                                        text = { Text("关闭「小说」入口", color = c.danger) },
                                        leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                        onClick = { menuToken = null; settings.updateShowNovelTab(false); onToast("已关闭「小说」入口") },
                                    )
                                    is PluginStore.Installed -> {
                                        val pl = entry.page.target
                                        DropdownMenuItem(
                                            text = { Text("停用该插件", color = c.danger) },
                                            leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                            onClick = { menuToken = null; app.plugins.setEnabled(pl.id, false); onToast("已停用「${entry.page.label}」") },
                                        )
                                        DropdownMenuItem(
                                            text = { Text("彻底卸载插件", color = c.danger) },
                                            leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                            onClick = { menuToken = null; app.plugins.remove(pl.id); onToast("已卸载「${pl.name}」") },
                                        )
                                    }
                                    is CMSSite -> {
                                        val site = entry.page.target
                                        DropdownMenuItem(
                                            text = { Text("停用采集站", color = c.danger) },
                                            leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                            onClick = { menuToken = null; app.cms.setEnabled(site.key, false); onToast("已停用「${entry.page.label}」") },
                                        )
                                        DropdownMenuItem(
                                            text = { Text("删除采集站", color = c.danger) },
                                            leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                            onClick = { menuToken = null; app.cms.remove(site.key); onToast("已删除「${site.name}」") },
                                        )
                                    }
                                }
                            }
                        }
                    }

                    is HomeTopEntry.Folder -> {
                        val lockedNow = entry.folder.locked && entry.folder.id !in settings.unlockedFolderIds
                        ChannelTab(
                            label = entry.folder.name,
                            on = on,
                            leadingIcon = folderIconVector(entry.folder.icon, lockedNow),
                            badgeText = if (lockedNow) "锁" else "${entry.members.size}",
                            onClick = { onSelectFolder(entry.folder, entry.members) },
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                menuToken = entry.token
                            },
                        )
                        DropdownMenu(
                            expanded = menuToken == entry.token,
                            onDismissRequest = { menuToken = null },
                        ) {
                            DropdownMenuItem(
                                text = { Text("编辑文件夹") },
                                leadingIcon = { Icon(Icons.Outlined.Edit, null, modifier = Modifier.size(18.dp)) },
                                onClick = { menuToken = null; onEditFolder(entry.folder) },
                            )
                            DropdownMenuItem(
                                text = { Text("添加 / 移出片源") },
                                leadingIcon = { Icon(Icons.Rounded.Add, null, modifier = Modifier.size(18.dp)) },
                                onClick = { menuToken = null; onEditFolder(entry.folder) },
                            )
                            DropdownMenuItem(
                                text = { Text("仅搜此文件夹") },
                                leadingIcon = { Icon(Icons.Filled.Search, null, tint = c.accent, modifier = Modifier.size(18.dp)) },
                                onClick = { menuToken = null; onSearchFolder(entry.folder.id) },
                            )
                            DropdownMenuItem(
                                text = { Text("整组停用片源") },
                                leadingIcon = { Icon(Icons.Outlined.PauseCircle, null, modifier = Modifier.size(18.dp)) },
                                onClick = {
                                    menuToken = null
                                    val pIds = entry.members.mapNotNull { (it.target as? PluginStore.Installed)?.id }
                                    if (pIds.isNotEmpty()) app.plugins.setEnabledBatch(pIds.toSet(), false)
                                    entry.members.mapNotNull { (it.target as? CMSSite)?.key }.forEach { app.cms.setEnabled(it, false) }
                                    onToast("已整组停用「${entry.folder.name}」片源")
                                },
                            )
                            DropdownMenuItem(
                                text = { Text(if (entry.folder.locked) "关闭隐私锁" else "开启隐私锁") },
                                leadingIcon = { Icon(if (entry.folder.locked) Icons.Outlined.LockOpen else Icons.Outlined.Lock, null, modifier = Modifier.size(18.dp)) },
                                onClick = {
                                    menuToken = null
                                    settings.updateFolder(entry.folder.copy(locked = !entry.folder.locked))
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("置顶此文件夹") },
                                leadingIcon = { Icon(Icons.Outlined.PushPin, null, modifier = Modifier.size(18.dp)) },
                                onClick = {
                                    menuToken = null
                                    settings.pinTopBarToken(entry.token, visibleTokens)
                                    onToast("已置顶「${entry.folder.name}」")
                                },
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("解散文件夹", color = c.danger) },
                                leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = c.danger, modifier = Modifier.size(18.dp)) },
                                onClick = {
                                    menuToken = null
                                    settings.dissolveFolder(entry.folder.id)
                                    onToast("已解散「${entry.folder.name}」，片源已放回顶栏")
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderMemberStrip(
    folder: app.iduanju.data.HomeFolder,
    members: List<HomePageRef>,
    activeKey: String,
    horizontalPadding: Dp,
    onSelectMember: (HomePageRef) -> Unit,
    onManageFolder: () -> Unit,
    onRenameSource: (HomePageRef) -> Unit,
    onToast: (String) -> Unit,
) {
    val c = IdjThemeColors
    val app = IdjApp.instance
    val settings = app.settings
    val haptic = LocalHapticFeedback.current
    var memberMenuKey by remember { mutableStateOf<String?>(null) }

    LazyRow(
        modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp),
        contentPadding = PaddingValues(horizontal = horizontalPadding),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        items(members, key = { it.key }) { m ->
            val on = m.key == activeKey
            Box {
                Box(
                    Modifier.clip(CircleShape)
                        .background(if (on) c.accentSoft else c.card)
                        .border(if (on) 1.dp else 0.8.dp, if (on) c.accent.copy(alpha = 0.55f) else c.cardBorder, CircleShape)
                        .combinedClickable(
                            onClick = { onSelectMember(m) },
                            onLongClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                memberMenuKey = m.key
                            },
                        )
                        .padding(horizontal = 12.dp, vertical = 5.dp),
                ) {
                    Text(m.label, color = if (on) c.accent else c.secondary, fontSize = 12.5.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Medium)
                }
                DropdownMenu(expanded = memberMenuKey == m.key, onDismissRequest = { memberMenuKey = null }) {
                    DropdownMenuItem(
                        text = { Text("移出文件夹到顶栏") },
                        onClick = {
                            memberMenuKey = null
                            settings.removeSourceFromFolder(m.key)
                            onToast("已将「${m.label}」移出「${folder.name}」")
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("修改显示别名") },
                        onClick = { memberMenuKey = null; onRenameSource(m) },
                    )
                    (m.target as? PluginStore.Installed)?.let { pl ->
                        DropdownMenuItem(
                            text = { Text("停用该插件", color = c.danger) },
                            onClick = { memberMenuKey = null; app.plugins.setEnabled(pl.id, false) },
                        )
                    }
                    (m.target as? CMSSite)?.let { site ->
                        DropdownMenuItem(
                            text = { Text("停用采集站", color = c.danger) },
                            onClick = { memberMenuKey = null; app.cms.setEnabled(site.key, false) },
                        )
                    }
                }
            }
        }
        item(key = "manage_folder_btn") {
            Box(
                Modifier.clip(CircleShape).background(c.card).border(0.8.dp, c.cardBorder, CircleShape)
                    .clickable(onClick = onManageFolder).padding(horizontal = 10.dp, vertical = 5.dp),
            ) {
                Text("+ 管理", color = c.secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun HomeFolderEditorDialog(
    initialFolder: app.iduanju.data.HomeFolder?,
    seedSourceKey: String? = null,
    allSources: List<HomePageRef>,
    onDismiss: () -> Unit,
    onSave: (app.iduanju.data.HomeFolder) -> Unit,
    onDissolve: (() -> Unit)? = null,
) {
    val c = IdjThemeColors
    val candidates = remember(allSources) { allSources.filter { it.canHideFromHome } }
    var name by remember { mutableStateOf(initialFolder?.name ?: "") }
    var icon by remember { mutableStateOf(initialFolder?.icon ?: "folder") }
    var locked by remember { mutableStateOf(initialFolder?.locked ?: false) }
    val selectedKeys = remember {
        mutableStateListOf<String>().apply {
            if (initialFolder != null) addAll(initialFolder.sourceKeys)
            else if (seedSourceKey != null) add(seedSourceKey)
        }
    }
    var filterQ by remember { mutableStateOf("") }
    val filtered = remember(candidates, filterQ) {
        val q = filterQ.trim()
        if (q.isEmpty()) candidates else candidates.filter { it.label.contains(q, true) || it.rawLabel.contains(q, true) }
    }

    GlassDialog(onDismiss, title = if (initialFolder == null) "新建文件夹" else "编辑文件夹") {
        Text(if (initialFolder == null) "新建顶栏文件夹" else "编辑文件夹 · ${initialFolder.name}", color = c.text, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(10.dp))
        GlassTextField(name, { name = it }, placeholder = "文件夹名称（如：短剧、影视、私密）")
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("folder" to "默认", "bolt" to "短剧", "film" to "影视", "server" to "采集").forEach { (ic, lb) ->
                val on = icon == ic
                Box(
                    Modifier.clip(CircleShape).background(if (on) c.accent else c.card)
                        .border(0.8.dp, if (on) c.accent else c.cardBorder, CircleShape)
                        .clickable { icon = ic }.padding(horizontal = 10.dp, vertical = 5.dp),
                ) {
                    Text(lb, color = if (on) c.onAccent else c.secondary, fontSize = 12.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Medium)
                }
            }
            Spacer(Modifier.weight(1f))
            Box(
                Modifier.clip(CircleShape).background(if (locked) c.accentSoft else c.card)
                    .border(0.8.dp, if (locked) c.accent else c.cardBorder, CircleShape)
                    .clickable { locked = !locked }.padding(horizontal = 10.dp, vertical = 5.dp),
            ) {
                Text(if (locked) "隐私锁: 开" else "隐私锁: 关", color = if (locked) c.accent else c.secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        if (candidates.size > 6) {
            Spacer(Modifier.height(8.dp))
            GlassTextField(filterQ, { filterQ = it }, placeholder = "搜索片源…")
        }
        Spacer(Modifier.height(8.dp))
        LazyColumn(Modifier.heightIn(max = 220.dp).fillMaxWidth()) {
            items(filtered, key = { it.key }) { item ->
                val checked = item.key in selectedKeys
                Row(
                    Modifier.fillMaxWidth().clickable {
                        if (checked) selectedKeys.remove(item.key) else selectedKeys.add(item.key)
                    }.padding(vertical = 8.dp, horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(if (checked) "✓ " else "○ ", color = if (checked) c.accent else c.tertiary, fontWeight = FontWeight.Bold)
                    Text(item.label, color = c.text, fontSize = 14.5.sp, fontWeight = if (checked) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f))
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            if (initialFolder != null && onDissolve != null) {
                GlassButton("解散", Modifier.weight(0.8f), ButtonTone.Glass) { onDissolve() }
            } else {
                GlassButton("取消", Modifier.weight(0.8f), ButtonTone.Glass) { onDismiss() }
            }
            GlassButton("保存 (${selectedKeys.size})", Modifier.weight(1.2f), ButtonTone.Tinted, enabled = selectedKeys.isNotEmpty()) {
                onSave(
                    app.iduanju.data.HomeFolder(
                        id = initialFolder?.id ?: "new",
                        name = name.ifBlank { "精选分组" },
                        icon = icon,
                        sourceKeys = selectedKeys.toList(),
                        lastActiveKey = initialFolder?.lastActiveKey ?: selectedKeys.firstOrNull(),
                        locked = locked,
                    )
                )
            }
        }
    }
}

/** Yimeng-inspired editorial channel tab: 24 sp heavy ink + hand-drawn scribble ring & wavy crayon underline. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ChannelTab(
    label: String,
    on: Boolean,
    leadingIcon: ImageVector? = null,
    badgeText: String? = null,
    onClick: () -> Unit,
    onLongClick: (() -> Unit)? = null,
) {
    val c = IdjThemeColors
    val drawn = remember { Animatable(if (on) 1f else 0f) }
    LaunchedEffect(on) {
        if (on) {
            drawn.snapTo(0.02f)
            drawn.animateTo(1f, tween(460, easing = FastOutSlowInEasing))
        } else {
            drawn.snapTo(0f)
        }
    }
    Box(
        Modifier.heightIn(min = 44.dp)
            .combinedClickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                role = Role.Tab,
                onClick = onClick,
                onLongClick = onLongClick,
            )
            .semantics { contentDescription = "home.channel.$label" },
        contentAlignment = Alignment.BottomStart,
    ) {
        Box(
            Modifier.padding(bottom = 7.dp).drawBehind {
                val p = drawn.value.coerceIn(0f, 1f)
                if (p > 0.03f) {
                    val cx = size.width / 2f
                    val cy = size.height / 2f
                    val rx = size.width * 0.56f + 6.dp.toPx()
                    val ry = size.height * 0.54f + 2.dp.toPx()
                    val fullPath = androidx.compose.ui.graphics.Path()
                    for (k in 0..32) {
                        val t = k.toFloat() / 32f
                        val ang = t * 2.0 * kotlin.math.PI * 1.08 - 0.35
                        val wob = (1.0 + 0.045 * kotlin.math.sin(ang * 3.0 + label.hashCode())).toFloat()
                        val x = cx + kotlin.math.cos(ang).toFloat() * wob * rx
                        val y = cy + kotlin.math.sin(ang).toFloat() * wob * ry
                        if (k == 0) fullPath.moveTo(x, y) else fullPath.lineTo(x, y)
                    }
                    val pm = androidx.compose.ui.graphics.PathMeasure()
                    pm.setPath(fullPath, false)
                    val seg = androidx.compose.ui.graphics.Path()
                    pm.getSegment(0f, pm.length * p, seg, true)
                    drawPath(seg, color = c.accent.copy(alpha = 0.28f), style = androidx.compose.ui.graphics.drawscope.Stroke(width = 1.4.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round))
                }
            },
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (leadingIcon != null) {
                    Icon(
                        leadingIcon,
                        null,
                        tint = if (on) c.accent else c.secondary,
                        modifier = Modifier.size(if (on) 16.dp else 14.dp).padding(end = 3.dp),
                    )
                }
                Text(
                    label,
                    color = if (on) c.text else c.secondary,
                    fontSize = if (on) 24.sp else 17.sp,
                    fontWeight = if (on) FontWeight.ExtraBold else FontWeight.Normal,
                    maxLines = 1,
                    softWrap = false,
                )
                if (badgeText != null) {
                    Spacer(Modifier.width(4.dp))
                    Box(
                        Modifier.clip(CircleShape)
                            .background(if (on) c.accent else c.card)
                            .padding(horizontal = 6.dp, vertical = 1.5.dp),
                    ) {
                        Text(
                            badgeText,
                            color = if (on) c.onAccent else c.secondary,
                            fontSize = 10.5.sp,
                            fontWeight = FontWeight.Bold,
                            fontFamily = FontFamily.Monospace,
                        )
                    }
                }
            }
        }
        if (drawn.value > 0.03f) {
            androidx.compose.foundation.Canvas(
                Modifier.offset(x = 1.dp).size(34.dp, 7.dp),
            ) {
                val fullPath = androidx.compose.ui.graphics.Path().apply {
                    moveTo(2f, size.height * 0.72f)
                    quadraticTo(size.width * 0.48f, size.height * 0.12f, size.width - 2f, size.height * 0.52f)
                }
                val pm = androidx.compose.ui.graphics.PathMeasure()
                pm.setPath(fullPath, false)
                val seg = androidx.compose.ui.graphics.Path()
                pm.getSegment(0f, pm.length * drawn.value.coerceIn(0f, 1f), seg, true)
                drawPath(
                    path = seg,
                    color = c.accent,
                    style = androidx.compose.ui.graphics.drawscope.Stroke(width = 3.2.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round),
                )
            }
        }
    }
}


@Composable
private fun FeedPage(source: HomeSource, onOpen: (String) -> Unit) {
    val subs = remember(source) { source.subs() }
    if (subs.isEmpty()) { EmptyState("「${source.label}」Android 版尚未移植", Modifier.padding(top = 80.dp)); return }
    val tab = subs.getOrNull(HomeSubSel.map[source.label] ?: 0) ?: subs.first()
    val boards = remember(tab) { (tab as? HomeTab.Hongguo)?.g?.let { g -> g.subs.map { BoardSpec.Hongguo(g, it) } } ?: emptyList() }
    val list = rememberSaveable(tab.subLabel, saver = LazyListState.Saver) { LazyListState() }
    ReportScrolled(list)
    LaunchedEffect(tab) { boards.firstOrNull()?.let { BoardCache.load(it) } }

    val subTabs: @Composable (Modifier) -> Unit = { m ->
        ContinuityCapsuleTabs(subs, tab, { it.subLabel }, { HomeSubSel.map[source.label] = subs.indexOf(it) }, m)
    }
    if (tab == HomeTab.ActorRank) {
        app.iduanju.ui.profile.ActorRankList(rootBottomInset() + 16.dp, list) { subTabs(Modifier.padding(bottom = 6.dp)) }
        return
    }
    val metrics = LocalLayoutMetrics.current
    val library = IdjApp.instance.library
    val watching by remember { derivedStateOf { library.continueWatching.take(10) } }
    val scope = rememberCoroutineScope()
    var refreshing by remember(tab) { mutableStateOf(false) }
    GlassPullToRefresh(refreshing, {
        if (!refreshing) scope.launch {
            refreshing = true
            try { boards.mapNotNull { BoardCache.load(it, force = true) }.joinAll() } finally { refreshing = false }
        }
    }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), list, PaddingValues(bottom = rootBottomInset() + 16.dp)) {
            if (subs.size > 1) item("tabs", "tabs") { subTabs(Modifier.padding(horizontal = metrics.pagePadding).padding(bottom = 16.dp)) }
            item("hero", "hero") { FeedHero(boards.firstOrNull(), onOpen) }
            if (source == HomeSource.hongguo && watching.isNotEmpty()) item("watching", "watching") {
                Box(Modifier.padding(top = 24.dp)) { ContinueRow(watching, onOpen) }
            }
            itemsIndexed(boards, key = { _, b -> b.id }, contentType = { _, _ -> "shelf" }) { n, b -> BoardShelf(b, n == 0, onOpen) }
        }
    }
}

private sealed interface PluginSubTab {
    val id: String
    val label: String
    data class Group(override val id: String, override val label: String, val boards: List<BoardSpec.Plugin>) : PluginSubTab
    data class ActorRank(val pluginId: String) : PluginSubTab {
        override val id get() = "actor:$pluginId"
        override val label get() = "剧星榜"
    }
}

internal object PluginEditorialCache {
    val categories = mutableStateMapOf<String, List<app.iduanju.core.cms.CMSCategory>>()
    val selectedTab = mutableStateMapOf<String, Int>()
    fun invalidate(pluginId: String) {
        categories.remove(pluginId)
        selectedTab.remove(pluginId)
    }
}

private fun buildPluginSubTabs(p: PluginStore.Installed, cats: List<app.iduanju.core.cms.CMSCategory>): List<PluginSubTab> {
    if (cats.isEmpty()) return emptyList()
    val groups = LinkedHashMap<String, Pair<String, MutableList<BoardSpec.Plugin>>>()
    fun addBoard(key: String, label: String, b: BoardSpec.Plugin) {
        groups.getOrPut(key) { label to mutableListOf() }.second.add(b)
    }

    val hasExplicitGroup = cats.any { !it.group.isNullOrBlank() }
    val dottedCount = cats.count { it.name.contains('·') }
    val rankCount = cats.count { it.isRank }

    when {
        hasExplicitGroup -> cats.forEach { c ->
            val g = c.group?.trim().orEmpty().ifEmpty { "推荐" }
            val tabLabel = if (g == "全部") "全部榜单" else g
            val raw = c.name.trim()
            val title = if (c.isRank && !raw.endsWith("榜")) "${raw}榜" else raw
            addBoard(g, tabLabel, BoardSpec.Plugin(p.id, c.id, title, c.isRank))
        }
        dottedCount >= 2 -> cats.forEach { c ->
            val parts = c.name.split('·', limit = 2).map { it.trim() }
            val g = if (parts.size == 2 && parts[0].isNotEmpty()) parts[0] else "全部"
            val suffix = if (parts.size == 2 && parts[1].isNotEmpty()) parts[1] else c.name.trim()
            val tabLabel = if (g == "全部") "全部榜单" else g
            val prefix = if (g == "全部") "" else g
            val rankSuffix = if (c.isRank && !suffix.endsWith("榜")) "${suffix}榜" else suffix
            addBoard(g, tabLabel, BoardSpec.Plugin(p.id, c.id, prefix + rankSuffix, c.isRank))
        }
        rankCount >= 2 -> cats.filter { it.isRank }.forEach { c ->
            val title = if (c.name.endsWith("榜")) c.name else "${c.name}榜"
            addBoard("榜单", "全部榜单", BoardSpec.Plugin(p.id, c.id, title, true))
        }
    }
    if (groups.isEmpty()) return emptyList()
    val out = mutableListOf<PluginSubTab>()
    groups.forEach { (k, pair) -> out += PluginSubTab.Group(k, pair.first, pair.second) }
    if (IdjApp.instance.plugins.hasCapability(p.id, "peopleRank")) {
        out += PluginSubTab.ActorRank(p.id)
    }
    return out
}

/** Native editorial home layout for plugins: SegmentedTabs + PosterHero + ContinueRow + BoardShelf + optional 剧星榜. */
@Composable
private fun PluginEditorialPage(p: PluginStore.Installed, isPrimary: Boolean, onOpen: (String) -> Unit) {
    val cats = PluginEditorialCache.categories[p.id]
    var bootstrapped by remember(p.id) { mutableStateOf(cats != null) }
    var bootErr by remember(p.id) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    suspend fun bootstrap(force: Boolean = false) {
        if (!force && PluginEditorialCache.categories[p.id] != null) {
            bootstrapped = true
            return
        }
        bootErr = null
        try {
            val (loadedCats, homePage) = withContext(Dispatchers.IO) {
                val v = IdjApp.instance.plugins.video(p.id)
                val first = v.list("", 1)
                v.categories to first
            }
            PluginEditorialCache.categories[p.id] = loadedCats
            val built = buildPluginSubTabs(p, loadedCats)
            val firstBoard = (built.firstOrNull() as? PluginSubTab.Group)?.boards?.firstOrNull()
            if (firstBoard != null && homePage.items.isNotEmpty()) {
                BoardCache.seed(firstBoard.id, homePage.items)
            }
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: Exception) {
            if (PluginEditorialCache.categories[p.id] == null) bootErr = (e as? app.iduanju.core.plugin.PluginException)?.friendly ?: (e.message ?: "加载失败")
        }
        bootstrapped = true
    }

    LaunchedEffect(p.id, p.version, cats == null) { bootstrap(cats == null) }

    val tabs = remember(p.id, cats) { buildPluginSubTabs(p, cats.orEmpty()) }
    if (!bootstrapped && cats == null) {
        val metrics = LocalLayoutMetrics.current
        Column(Modifier.fillMaxSize().padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(24.dp)) {
            SkeletonBlock(Modifier.padding(horizontal = metrics.pagePadding).fillMaxWidth().height(if (metrics.tier == SizeTier.Compact) 178.dp else 204.dp), 22.dp)
            Row(Modifier.padding(horizontal = metrics.pagePadding), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                repeat(if (metrics.tier == SizeTier.Compact) 3 else 5) { PosterSkeleton(Modifier.weight(1f)) }
            }
        }
        return
    }
    if (bootErr != null && cats == null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            ErrorState("加载失败", note = bootErr) { scope.launch { bootstrap(true) } }
        }
        return
    }
    if (tabs.isEmpty()) {
        PluginFeedPage(p, onOpen, isPrimary = isPrimary)
        return
    }

    val selIdx = (PluginEditorialCache.selectedTab[p.id] ?: 0).coerceIn(0, tabs.lastIndex)
    val active = tabs[selIdx]
    val list = rememberSaveable("pl:${p.id}:${active.id}", saver = LazyListState.Saver) { LazyListState() }
    ReportScrolled(list)

    val subTabs: @Composable (Modifier) -> Unit = { m ->
        if (tabs.size > 4) {
            LazyRow(m.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(tabs, key = { it.id }) { t ->
                    OptionChip(t.label, t == active, minHeight = 36.dp) {
                        PluginEditorialCache.selectedTab[p.id] = tabs.indexOf(t).coerceAtLeast(0)
                    }
                }
            }
        } else {
            ContinuityCapsuleTabs(tabs, active, { it.label }, { PluginEditorialCache.selectedTab[p.id] = tabs.indexOf(it).coerceAtLeast(0) }, m)
        }
    }

    if (active is PluginSubTab.ActorRank) {
        app.iduanju.ui.profile.ActorRankList(rootBottomInset() + 16.dp, list, preferredPluginId = p.id) {
            if (tabs.size > 1) subTabs(Modifier.padding(bottom = 6.dp))
        }
        return
    }

    val boards = (active as PluginSubTab.Group).boards
    LaunchedEffect(p.id, active.id) { boards.firstOrNull()?.let { BoardCache.load(it) } }
    val metrics = LocalLayoutMetrics.current
    val library = IdjApp.instance.library
    val watching by remember { derivedStateOf { library.continueWatching.take(10) } }
    var refreshing by remember(p.id, active.id) { mutableStateOf(false) }

    GlassPullToRefresh(refreshing, {
        if (!refreshing) scope.launch {
            refreshing = true
            try { boards.mapNotNull { BoardCache.load(it, force = true) }.joinAll() } finally { refreshing = false }
        }
    }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), list, PaddingValues(bottom = rootBottomInset() + 16.dp)) {
            if (tabs.size > 1) item("tabs", "tabs") { subTabs(Modifier.padding(horizontal = metrics.pagePadding).padding(bottom = 16.dp)) }
            item("hero", "hero") { FeedHero(boards.firstOrNull(), onOpen) }
            if (isPrimary && watching.isNotEmpty()) item("watching", "watching") {
                Box(Modifier.padding(top = 24.dp)) { ContinueRow(watching, onOpen) }
            }
            itemsIndexed(boards, key = { _, b -> b.id }, contentType = { _, _ -> "shelf" }) { n, b -> BoardShelf(b, n == 0, onOpen) }
        }
    }
}

private const val HERO_PICKS = 5

/** Hero of the first board: its top picks, a skeleton while they load, or a retry block. */
@Composable
private fun FeedHero(board: BoardSpec?, onOpen: (String) -> Unit) {
    val items = board?.let { BoardCache.items[it.id] }
    val picks = remember(items) { items?.take(HERO_PICKS).orEmpty() }
    val failed = board?.let { BoardCache.failed[it.id] }
    when {
        picks.isNotEmpty() -> PosterHero(board!!.title, picks, onOpen)
        items == null && failed != null -> ErrorState("加载失败", note = failed) { BoardCache.load(board, force = true) }
        items == null -> SkeletonBlock(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(if (LocalLayoutMetrics.current.tier == SizeTier.Compact) 178.dp else 204.dp), 22.dp)
    }
}

private val HeroShape = RoundedCornerShape(22.dp)
private val HeroGold = Color(0xFFF2B55C)
private val NoFontPadding = PlatformTextStyle(includeFontPadding = false)
private val HeroKicker = TextStyle(fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.ExtraBold, letterSpacing = 0.6.sp, platformStyle = NoFontPadding)
private val HeroTitle = TextStyle(fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.Bold, platformStyle = NoFontPadding)
private val HeroMeta = TextStyle(fontSize = 12.sp, lineHeight = 18.sp, platformStyle = NoFontPadding)
private val HeroButton = TextStyle(fontSize = 13.sp, lineHeight = 16.sp, fontWeight = FontWeight.SemiBold, platformStyle = NoFontPadding)
private val HeroScrim = Brush.linearGradient(listOf(Color.Black.copy(0.18f), Color.Black.copy(0.62f)))
private val HeroSideScrim = Brush.linearGradient(listOf(Color.Black.copy(0.42f), Color.Black.copy(0.70f)))
private const val HERO_CTA = "查看详情"
private val CtaPad = 14.dp
private val CtaIcon = 14.dp
private val CtaGap = 6.dp

private fun heroKicker(board: String, i: Int) = if (board.isEmpty()) "TOP ${i + 1}" else "$board · TOP ${i + 1}"
private fun heroMeta(s: HGSeries) = listOf(
    listOfNotNull(s.tags.take(2).joinToString(" · ").ifEmpty { null }, if (s.episodeCount > 0) "${s.episodeCount} 集" else null).joinToString(" · "),
    if (s.playCount > 0) DS.count(s.playCount) + "热度" else ""
).filter { it.isNotEmpty() }

/** Sizes shared by every hero page, measured once per (picks, width, font scale). */
@Immutable
private class HeroMetrics(val poster: Dp, val cardHeight: Dp, val ctaWidth: Dp, val pillHeight: Dp, val touchHeight: Dp, val footerHeight: Dp, val stackedFooter: Boolean)

/** Spec 10/11: intrinsic-height poster/info grid. Android font metrics must never
 * consume the footer's measurement budget (a constrained Column shrank the CTA).
 * Measure all real pager titles first so every page shares one sufficient height. */
@Composable
internal fun PosterHero(board: String, picks: List<HGSeries>, onOpen: (String) -> Unit, horizontalPadding: Dp = LocalLayoutMetrics.current.pagePadding) {
    val pager = rememberPagerState { picks.size }
    // Follows settledPage: currentPage flips halfway through the animation, which would restart the wait
    // and cancel the scroll, leaving the hero stuck between two pages.
    LaunchedEffect(pager, picks.size) {
        if (picks.size > 1) snapshotFlow { pager.settledPage }.collectLatest { page ->
            delay(6000)
            if (!pager.isScrollInProgress) heroScrollTo(pager, (page + 1) % picks.size)
        }
    }
    val density = LocalDensity.current
    val measurer = rememberTextMeasurer()
    // Material Text merges the ambient style (including letter spacing). Measure
    // that same resolved style, not a partial style that underestimates the label.
    val ambient = LocalTextStyle.current
    val buttonStyle = remember(ambient) { ambient.merge(HeroButton) }
    val metrics = LocalLayoutMetrics.current
    val scope = rememberCoroutineScope()
    // Tablet: the hero card takes ~62 % and a 「热播速览」 stack fills the rest, so a wide window never shows one
    // small poster in front of an empty dark gradient.
    val withSide = metrics.tier != SizeTier.Compact && picks.size > 1
    BoxWithConstraints(Modifier.padding(horizontal = horizontalPadding).fillMaxWidth()) {
        val sideGap = 16.dp
        val heroWidth = if (withSide) (maxWidth - sideGap) * 0.64f else maxWidth
        // Ambient Glass Stage cinema proportions on tablets; exact 112 dp poster preserved on phones.
        val posterMax = when (metrics.tier) {
            SizeTier.Expanded -> 152.dp
            SizeTier.Medium -> 134.dp
            SizeTier.Compact -> 112.dp
        }
        val m = remember(picks, board, heroWidth, posterMax, density, measurer, buttonStyle) {
            val posterWidth = minOf(posterMax, (heroWidth - 28.dp - 14.dp - 160.dp).coerceAtLeast(80.dp))
            val infoWidth = heroWidth - 28.dp - posterWidth - 14.dp
            val infoPx = with(density) { infoWidth.roundToPx() }
            fun textHeight(text: String, style: TextStyle, lines: Int) = with(density) {
                measurer.measure(text, style, maxLines = lines, overflow = TextOverflow.Ellipsis,
                    constraints = Constraints(maxWidth = infoPx)).size.height.toDp()
            }
            val ctaWidth = with(density) {
                val labelWidth = measurer.measure(HERO_CTA, buttonStyle, maxLines = 1, softWrap = false).size.width
                (labelWidth + 2 * CtaPad.roundToPx() + CtaIcon.roundToPx() + CtaGap.roundToPx()).toDp()
            }
            val pillHeight = with(density) { 16.sp.toDp() + 12.dp }.coerceAtLeast(32.dp)
            val touchHeight = maxOf(48.dp, pillHeight)
            val dotsWidth = if (picks.size > 1) (14 + (picks.size - 1) * 9).dp else 0.dp
            val stackedFooter = picks.size > 1 && infoWidth < ctaWidth + dotsWidth + 8.dp
            val footerHeight = touchHeight + if (stackedFooter) 12.dp else 0.dp
            val infoHeight = picks.mapIndexed { i, s ->
                val meta = heroMeta(s)
                4.dp + textHeight(heroKicker(board, i), HeroKicker, 1) + 6.dp + textHeight(s.title, HeroTitle, 2) +
                    (if (meta.isEmpty()) 0.dp else 7.dp + meta.map { textHeight(it, HeroMeta, 1) }.fold(0.dp) { a, b -> a + b }) +
                    8.dp + footerHeight
            }.maxOrNull() ?: 149.dp
            HeroMetrics(posterWidth, maxOf(posterWidth * 4 / 3, infoHeight) + 28.dp, ctaWidth, pillHeight, touchHeight, footerHeight, stackedFooter)
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(sideGap)) {
            Box(Modifier.width(heroWidth).height(m.cardHeight)
                .shadow(15.dp, HeroShape, ambientColor = Color.Black.copy(0.22f), spotColor = Color.Black.copy(0.22f))
                .clip(HeroShape).background(Color(0xFF241A1A))) {
                HeroBackdrop(picks, pager)
                Box(Modifier.fillMaxSize().background(HeroScrim))
                HorizontalPager(pager, Modifier.fillMaxSize().testTag("home.hero.pager")) { i -> picks.getOrNull(i)?.let { HeroPage(i, it, board, picks.size, pager, m, buttonStyle, onOpen) } }
            }
            if (withSide) HeroSideStack(board, picks, pager, Modifier.weight(1f).height(m.cardHeight), onOpen) { i ->
                scope.launch { heroScrollTo(pager, i) }
            }
        }
    }
}

private suspend fun heroScrollTo(pager: PagerState, page: Int) = pager.animateScrollToPage(page, animationSpec = DS.panel())

/** Poster colours behind the hero; only this layer follows the page change. */
@Composable
private fun HeroBackdrop(picks: List<HGSeries>, pager: PagerState) {
    val cover by remember(picks, pager) { derivedStateOf { picks.getOrNull(pager.currentPage)?.cover } }
    Crossfade(cover, animationSpec = Motion.fade(Motion.LONG), label = "heroBg") { url -> BlurredCover(url, Modifier.fillMaxSize().scale(1.5f), 0.85f) }
}

@Composable
private fun HeroPage(i: Int, s: HGSeries, board: String, count: Int, pager: PagerState, m: HeroMetrics, buttonStyle: TextStyle, onOpen: (String) -> Unit) {
    Row(Modifier.fillMaxSize().testTag("home.hero.page.$i").graphicsLayer { alpha = 1f - kotlin.math.abs(pager.getOffsetDistanceInPages(i)).coerceIn(0f, 1f) * 1.6f }
        .pressClick(0.98f, label = "${heroKicker(board, i)}，${s.title}") {
            app.iduanju.data.Catalog.rememberPreview(s.seriesId, s.title, s.cover)
            onOpen(s.seriesId)
        }.padding(14.dp), verticalAlignment = Alignment.Top) {
        PosterArt(s.cover, Modifier.size(m.poster, m.poster * 4 / 3), badge = HomeFmt.progress(s)?.let { DS.spaced(it) })
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f).fillMaxHeight().padding(top = 3.dp, bottom = 1.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                app.iduanju.ui.components.DoodleSparkle(Color(0xFFC8F542), size = 9.dp)
                Text(heroKicker(board, i), Modifier.testTag("home.hero.kicker.$i"), color = Color(0xFFC8F542), style = HeroKicker, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(s.title, Modifier.padding(top = 6.dp).testTag("home.hero.title.$i"), color = Color.White, style = HeroTitle, maxLines = 2, overflow = TextOverflow.Ellipsis)
            heroMeta(s).forEachIndexed { j, line ->
                Text(line, Modifier.padding(top = if (j == 0) 7.dp else 0.dp).testTag("home.hero.meta.$i.$j"),
                    color = Color.White.copy(0.74f), style = HeroMeta, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.weight(1f).heightIn(min = 8.dp))
            val prog = remember(s.seriesId) { IdjApp.instance.library.progress(s.seriesId) }
            val cta: @Composable () -> Unit = { HeroCta(i, m, buttonStyle, prog?.fraction ?: 0f) { onOpen(s.seriesId) } }
            if (m.stackedFooter) Column(Modifier.fillMaxWidth().height(m.footerHeight)) {
                cta()
                Box(Modifier.fillMaxWidth().height(12.dp), contentAlignment = Alignment.CenterEnd) { HeroDots(i, count, pager) }
            } else Row(Modifier.fillMaxWidth().height(m.footerHeight), verticalAlignment = Alignment.CenterVertically) {
                cta(); Spacer(Modifier.weight(1f)); HeroDots(i, count, pager)
            }
        }
    }
}

/** Explicit 48 dp hit slot; Ambient Glass Stage crisp white pill with embedded #286DEF progress rail on tablets. */
@Composable
private fun HeroCta(i: Int, m: HeroMetrics, style: TextStyle, resumeFraction: Float = 0f, onClick: () -> Unit) {
    val tablet = LocalLayoutMetrics.current.tier != SizeTier.Compact
    Box(Modifier.height(m.touchHeight).width(m.ctaWidth).testTag("home.hero.cta.$i")
        .pressClick(0.98f, label = HERO_CTA, onClick = onClick), contentAlignment = Alignment.Center) {
        if (tablet) {
            Box(Modifier.fillMaxWidth().height(m.pillHeight.coerceAtLeast(38.dp)).testTag("home.hero.pill.$i")
                .clip(CircleShape).background(Color(0xFFF8FAFD))) {
                Row(Modifier.fillMaxSize().padding(horizontal = CtaPad),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(CtaGap)) {
                    Icon(Icons.Filled.PlayArrow, null, Modifier.size(CtaIcon), tint = Color(0xFF111317))
                    Text(HERO_CTA, Modifier.weight(1f).testTag("home.hero.ctaText.$i"), color = Color(0xFF111317), style = style, maxLines = 1, softWrap = false)
                }
                if (resumeFraction > 0.01f) {
                    Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(3.5.dp).background(Color(0xFFC8F542).copy(alpha = 0.24f))) {
                        Box(Modifier.fillMaxHeight().fillMaxWidth(resumeFraction.coerceIn(0.06f, 1f)).background(Color(0xFFC8F542)))
                    }
                }
            }
        } else {
            // Glass CTA over the blurred hero on phones, following 我的 → 液态玻璃 / 毛玻璃.
            Row(Modifier.fillMaxWidth().height(m.pillHeight).testTag("home.hero.pill.$i")
                .glassSurface(CircleShape, dark = true, shadowRadius = 6.dp, fallbackAlpha = 0.70f, activeOverlay = Color.White.copy(alpha = 0.10f))
                .padding(horizontal = CtaPad),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(CtaGap)) {
                Icon(Icons.Filled.PlayArrow, null, Modifier.size(CtaIcon), tint = Color.White)
                Text(HERO_CTA, Modifier.weight(1f).testTag("home.hero.ctaText.$i"), color = Color.White, style = style, maxLines = 1, softWrap = false)
            }
        }
    }
}

@Composable
private fun HeroDots(i: Int, count: Int, pager: PagerState) {
    if (count <= 1) return
    val current = pager.currentPage
    Row(Modifier.testTag("home.hero.dots.$i").semantics { contentDescription = "第 ${current + 1} 部，共 $count 部" }, horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        repeat(count) { n ->
            val w by animateDpAsState(if (n == current) 16.dp else 5.dp, DS.select(), label = "dot")
            Box(Modifier.size(w, 5.dp).clip(CircleShape).background(if (n == current) Color(0xFFC8F542) else Color.White.copy(0.38f)))
        }
    }
}

/**
 * Tablet-only 「热播速览」 companion to the hero: the other picks of the same board as compact rows on the same
 * blurred-cover material, so the hero row is balanced edge to edge. Tapping a row focuses it in the hero; the
 * round arrow opens its detail page.
 */
@Composable
private fun HeroSideStack(board: String, picks: List<HGSeries>, pager: PagerState, modifier: Modifier, onOpen: (String) -> Unit, onFocus: (Int) -> Unit) {
    val others by remember(picks, pager) { derivedStateOf { picks.indices.filter { it != pager.currentPage }.take(3) } }
    Box(modifier
        .shadow(15.dp, HeroShape, ambientColor = Color.Black.copy(0.22f), spotColor = Color.Black.copy(0.22f))
        .clip(HeroShape).background(Color(0xFF1E1A22))) {
        Crossfade(picks.getOrNull(others.firstOrNull() ?: 0)?.cover, animationSpec = Motion.fade(Motion.LONG), label = "heroSideBg") { url ->
            BlurredCover(url, Modifier.fillMaxSize().scale(1.6f), 0.7f)
        }
        Box(Modifier.fillMaxSize().background(HeroSideScrim))
        Column(Modifier.fillMaxSize().padding(horizontal = 14.dp, vertical = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("热播速览", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.width(6.dp))
                if (board.isNotEmpty()) Text(board, color = Color.White.copy(0.55f), fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.height(6.dp))
            Column(Modifier.weight(1f).fillMaxWidth(), verticalArrangement = Arrangement.SpaceEvenly) {
                others.forEach { i ->
                    val s = picks[i]
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                        .testTag("home.hero.side.$i").pressClick(0.98f, label = s.title) { onFocus(i) }.padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(36.dp, 48.dp).clip(RoundedCornerShape(7.dp)).background(Color.White.copy(0.1f))) {
                            AsyncImage(s.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                        }
                        Spacer(Modifier.width(10.dp))
                        Text("${i + 1}", color = HeroGold, fontSize = 16.sp, fontWeight = FontWeight.Black,
                            fontStyle = androidx.compose.ui.text.font.FontStyle.Italic, modifier = Modifier.width(18.dp))
                        Column(Modifier.weight(1f)) {
                            Text(s.title, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            val meta = homeShelfMeta(s)
                            if (meta.isNotEmpty()) Text(meta, color = Color.White.copy(0.62f), fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Box(Modifier.size(44.dp).pressClick(label = "打开 ${s.title}") { onOpen(s.seriesId) }, contentAlignment = Alignment.Center) {
                            Box(Modifier.size(30.dp).clip(CircleShape).background(Color.White.copy(0.14f)), contentAlignment = Alignment.Center) {
                                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(18.dp), tint = Color.White)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun HomeBadge(text: String, modifier: Modifier = Modifier) {
    Box(modifier.heightIn(min = 17.dp).clip(RoundedCornerShape(5.dp)).background(Color.Black.copy(0.62f)).padding(horizontal = 5.dp), contentAlignment = Alignment.Center) {
        Text(text, color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** ui-redesign 10/11 `.hs`: one board as section header + horizontal row of 112 dp cells; loads when it is about to show. */
@Composable
private fun BoardShelf(b: BoardSpec, first: Boolean, onOpen: (String) -> Unit) {
    val go = app.iduanju.ui.LocalNavigate.current
    val metrics = LocalLayoutMetrics.current
    LaunchedEffect(b.id) { BoardCache.load(b) }
    val items = BoardCache.items[b.id]
    val failed = items == null && BoardCache.failed.containsKey(b.id)
    val useTabletMatrix = first && metrics.tier != SizeTier.Compact
    val cols = metrics.posterCols
    // 第一个榜单一律跳过 hero 里已展示的剧；平板端首榜按列数整行截断为无框海报矩阵，消除第二行大面积空位。
    val list = remember(items, first, useTabletMatrix, cols, metrics.shelfItemCount) {
        val rem = items?.drop(if (first) HERO_PICKS else 0)
        if (rem == null) null
        else if (useTabletMatrix) {
            val fullRows = (rem.size / cols) * cols
            val count = if (fullRows > 0) minOf(fullRows, cols * 2) else cols
            rem.take(count)
        } else {
            rem.take(metrics.shelfItemCount)
        }
    }
    val cell = metrics.shelfCardWidth
    val gap = if (metrics.tier == SizeTier.Compact) 10.dp else 14.dp
    Column(Modifier.padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        SectionHeader2(b.title, if (failed) "加载失败，下拉重试" else null, inset = metrics.pagePadding) { MoreLink { go(b.route) } }
        if (!failed) {
            if (useTabletMatrix) {
                val cols = metrics.posterCols
                val rows = (list ?: emptyList()).chunked(cols)
                Column(Modifier.padding(horizontal = metrics.pagePadding), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                    if (list == null) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                            repeat(cols) { PosterSkeleton(Modifier.weight(1f)) }
                        }
                    } else {
                        rows.forEach { rowItems ->
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                rowItems.forEach { s ->
                                    app.iduanju.ui.category.PosterCell(s, null, homeShelfMeta(s), onOpen, Modifier.weight(1f))
                                }
                                repeat(cols - rowItems.size) { Spacer(Modifier.weight(1f)) }
                            }
                        }
                    }
                }
            } else {
                LazyRow(contentPadding = PaddingValues(horizontal = metrics.pagePadding), horizontalArrangement = Arrangement.spacedBy(gap), userScrollEnabled = list != null) {
                    if (list == null) items(if (metrics.tier == SizeTier.Compact) 4 else 9, key = { "skeleton$it" }, contentType = { "skeleton" }) { PosterSkeleton(Modifier.width(cell)) }
                    else items(list, key = { it.seriesId }, contentType = { "poster" }) { s ->
                        app.iduanju.ui.category.PosterCell(s, null, homeShelfMeta(s), onOpen, Modifier.width(cell))
                    }
                }
            }
        }
    }
}

/** "悬疑 · 96 集". */
private fun homeShelfMeta(s: HGSeries): String {
    val parts = listOfNotNull(s.tags.firstOrNull(), if (s.episodeCount > 0) "${s.episodeCount} 集" else null)
    return if (parts.isEmpty()) (if (s.playCount > 0) DS.count(s.playCount) + "热度" else HomeFmt.meta(s)) else parts.joinToString(" · ")
}

private object HomeSharedCardGate {
    var activeKey by mutableStateOf<String?>(null)
}

/** iOS HomePosterCard: 3:4 poster r10 + 0.6 border, 13 semibold 2 lines, 11 meta. */
@Composable
fun HomePosterCard(s: HGSeries, onOpen: (String) -> Unit) {
    val c = IdjThemeColors
    val slotHash = androidx.compose.runtime.currentCompositeKeyHash
    val cardKey = remember(slotHash, s.seriesId) { "$slotHash:${s.seriesId}" }
    val shareActive by remember(cardKey) { derivedStateOf { HomeSharedCardGate.activeKey == cardKey } }
    Column(Modifier.pressClick(0.97f) {
        HomeSharedCardGate.activeKey = cardKey
        app.iduanju.data.Catalog.rememberPreview(s.seriesId, s.title, s.cover)
        onOpen(s.seriesId)
    }) {
        Box(
            Modifier
                .fillMaxWidth()
                .aspectRatio(3f / 4f)
                .then(if (shareActive) Modifier.continuitySharedElement("poster-${s.seriesId}") else Modifier)
                .clip(RoundedCornerShape(10.dp))
                .background(c.glass)
                .border(0.6.dp, c.text.copy(0.12f), RoundedCornerShape(10.dp)),
        ) {
            AsyncImage(s.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            HomeFmt.progress(s)?.let { HomeBadge(it, Modifier.align(Alignment.BottomEnd).padding(5.dp)) }
        }
        Text(
            s.title,
            color = c.text,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            lineHeight = 17.sp,
            modifier = Modifier.padding(top = 7.dp).then(if (shareActive) Modifier.continuitySharedElement("title-${s.seriesId}") else Modifier),
        )
        val meta = HomeFmt.meta(s)
        if (meta.isNotEmpty()) Text(meta, color = c.secondary, fontSize = 11.sp, maxLines = 1, modifier = Modifier.padding(top = 2.dp))
    }
}

@Composable
fun PosterCard(s: HGSeries, onOpen: (String) -> Unit) = HomePosterCard(s, onOpen)

/** ui-redesign 10 `.cw`: 296 dp cards on phones; equal-width 4-col (Expanded) / 2-col (Medium) cinema grid on tablets. */
@Composable
internal fun ContinueRow(list: List<WatchProgress>, onOpen: (String) -> Unit, onPlay: ((WatchProgress) -> Unit)? = null) {
    val go = app.iduanju.ui.LocalNavigate.current
    val metrics = LocalLayoutMetrics.current
    val play: (WatchProgress) -> Unit = onPlay ?: { p -> go(Routes.resume(p)) }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        SectionHeader2("继续观看", inset = metrics.pagePadding) { MoreLink { go("library/history") } }
        if (metrics.continueGridCols > 0) {
            val cols = metrics.continueGridCols
            val visible = list.take(cols)
            Row(
                Modifier.fillMaxWidth().padding(horizontal = metrics.pagePadding),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                visible.forEach { p ->
                    TabletContinueCard(p, onOpen, play, Modifier.weight(1f))
                }
                repeat(cols - visible.size) { Spacer(Modifier.weight(1f)) }
            }
        } else {
            LazyRow(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                items(list.take(10), key = { it.seriesId }, contentType = { "watching" }) { p ->
                    ContinueCard(p, onOpen, play, Modifier.animateItem().width(metrics.continueCardWidth))
                }
            }
        }
    }
}

@Composable
private fun TabletContinueCard(p: WatchProgress, onOpen: (String) -> Unit, onPlay: (WatchProgress) -> Unit, modifier: Modifier) {
    val c = IdjThemeColors
    var menu by remember { mutableStateOf(false) }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(16f / 9f)
                .clip(RoundedCornerShape(14.dp))
                .background(Brush.linearGradient(listOf(Color(0xFF232836), Color(0xFF141720))))
                .pressLongClick(0.98f, label = p.title, longLabel = "删除观看记录", onLongClick = { menu = true }) { onOpen(p.seriesId) },
        ) {
            if (p.cover.isNotBlank()) {
                AsyncImage(p.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, alignment = Alignment.TopCenter)
            } else {
                Icon(Icons.Filled.PlayArrow, null, Modifier.align(Alignment.Center).size(30.dp), tint = Color.White.copy(0.22f))
            }
            Box(
                Modifier.fillMaxSize().background(
                    Brush.verticalGradient(
                        0f to Color.Black.copy(0.04f),
                        0.54f to Color.Black.copy(0.20f),
                        1f to Color.Black.copy(0.68f),
                    ),
                ),
            )
            Box(
                Modifier.align(Alignment.BottomEnd).padding(end = 10.dp, bottom = 11.dp).size(36.dp)
                    .glassSurface(CircleShape, dark = true, shadowRadius = 6.dp, fallbackAlpha = 0.65f, activeOverlay = Color.White.copy(0.10f))
                    .pressClick(label = "继续播放 ${p.title}") { onPlay(p) },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Filled.PlayArrow, null, Modifier.size(18.dp).offset(x = 1.dp), tint = Color.White)
            }
            Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(3.dp).background(Color.White.copy(0.22f))) {
                Box(Modifier.fillMaxHeight().fillMaxWidth(p.fraction.coerceIn(0.04f, 1f)).background(c.accent))
            }
            GlassMenu(menu, { menu = false }) {
                GlassMenuItem("删除观看记录", icon = Icons.Outlined.Delete, destructive = true) { menu = false; IdjApp.instance.library.removeProgress(p.seriesId) }
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(p.title, color = c.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(remember(p.resumeLabel) { DS.spaced(p.resumeLabel) }, color = c.secondary, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun ContinueCard(p: WatchProgress, onOpen: (String) -> Unit, onPlay: (WatchProgress) -> Unit, modifier: Modifier) {
    val c = IdjThemeColors
    var menu by remember { mutableStateOf(false) }
    Box(modifier) {
        Row(Modifier.fillMaxWidth().pressLongClick(0.98f, label = p.title, longLabel = "删除观看记录", onLongClick = { menu = true }) { onOpen(p.seriesId) }
            .dsCard(18.dp).padding(start = 10.dp, end = 9.dp, top = 10.dp, bottom = 10.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(52.dp, 69.dp).clip(RoundedCornerShape(8.dp)).background(c.glass)) {
                AsyncImage(p.cover, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            }
            Column(Modifier.weight(1f)) {
                Text(p.title, color = c.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(remember(p.resumeLabel) { DS.spaced(p.resumeLabel) }, color = c.secondary, fontSize = 12.sp, maxLines = 1, modifier = Modifier.padding(top = 2.dp))
                DSProgressBar(p.fraction, Modifier.padding(top = 9.dp))
            }
            Box(Modifier.size(44.dp).pressClick(label = "继续播放 ${p.title}") { onPlay(p) }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(38.dp).clip(CircleShape).background(c.text), contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.PlayArrow, null, Modifier.size(18.dp).offset(x = 1.dp), tint = c.bg)
                }
            }
        }
        GlassMenu(menu, { menu = false }) {
            GlassMenuItem("删除观看记录", icon = Icons.Outlined.Delete, destructive = true) { menu = false; IdjApp.instance.library.removeProgress(p.seriesId) }
        }
    }
}
