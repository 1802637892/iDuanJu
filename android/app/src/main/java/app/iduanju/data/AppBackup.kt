package app.iduanju.data

import android.content.Context
import android.util.Base64
import app.iduanju.IdjApp
import app.iduanju.core.cms.CMSCategory
import app.iduanju.core.cms.CMSSite
import app.iduanju.core.hls.HLSAdFilter
import app.iduanju.core.manga.MangaItem
import app.iduanju.core.novel.LegadoCookies
import app.iduanju.core.novel.LegadoLogin
import app.iduanju.core.novel.LegadoReplaceStore
import app.iduanju.core.novel.NovelCache
import app.iduanju.core.novel.NovelChapter
import app.iduanju.core.novel.NovelHit
import app.iduanju.core.plugin.DomainRule
import app.iduanju.core.plugin.PluginBundle
import app.iduanju.core.plugin.PluginSubscription
import app.iduanju.core.tg.TGChannel
import app.iduanju.core.tvbox.LenientJson
import app.iduanju.core.tvbox.TVBoxState
import app.iduanju.manga.MangaStore
import app.iduanju.music.LXDeclaredPlatform
import app.iduanju.music.LXMusicSourceConfig
import app.iduanju.music.MusicEntitlement
import app.iduanju.music.MusicFreePluginConfig
import app.iduanju.music.MusicFreeSubscription
import app.iduanju.music.MusicNASConfig
import app.iduanju.music.MusicPlaylist
import app.iduanju.music.MusicSourceKind
import app.iduanju.music.MusicSourcePref
import app.iduanju.music.MusicStore
import app.iduanju.music.MusicSyncMeta
import app.iduanju.music.MusicTrack
import app.iduanju.novel.NovelProgressStore
import app.iduanju.novel.NovelSyncBus
import app.iduanju.plugin.PluginStore
import app.iduanju.ui.home.BoardCache
import app.iduanju.ui.home.HomeCacheRevision
import app.iduanju.ui.home.HomeFingerprint
import app.iduanju.ui.home.HomeStateSnapshot
import app.iduanju.ui.home.PluginEditorialCache
import app.iduanju.ui.home.applyRestore
import app.iduanju.ui.home.homeRefreshGate
import app.iduanju.ui.home.toFingerprint
import app.iduanju.ui.profile.invalidateActorRanking
import app.iduanju.ui.search.clearSearchHotCache
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.Deflater
import java.util.zip.Inflater

/**
 * Full-fidelity local backup & smart-merge restore (`.idjbackup`).
 *
 * Binary framing (`IDJB\x01` + raw deflate RFC 1951) and JSON schema are 100% compatible with iOS `AppBackup.swift`,
 * including the `portable` cross-platform payload so iOS <-> Android WebDAV sync merges watch progress, favorites,
 * installed plugins, subscriptions, MacCMS sites, TVBox configs, Legado book sources, manga & TG channels seamlessly.
 */
object AppBackup {
    const val FILE_EXTENSION = "idjbackup"
    const val MAGIC_STRING = "idjbackup-v1"
    private val BINARY_HEADER = byteArrayOf(0x49, 0x44, 0x4A, 0x42, 0x01) // "IDJB" + v1

    data class RestoreSummary(
        val plugins: Int = 0,
        val cmsSites: Int = 0,
        val favorites: Int = 0,
        val history: Int = 0,
        val bookSources: Int = 0,
        val books: Int = 0,
        /** 本次真正从云端拉下来的观看进度（远端比本地新或本地没有），电视端「最近一次从云端合并」用它接着看。 */
        val pulled: List<WatchProgress> = emptyList(),
    ) {
        val toastText: String
            get() {
                val parts = ArrayList<String>()
                if (plugins > 0) parts += "插件 $plugins 个"
                if (cmsSites > 0) parts += "采集站 $cmsSites 个"
                if (favorites > 0) parts += "收藏 $favorites 部"
                if (history > 0) parts += "历史 $history 条"
                if (bookSources > 0) parts += "书源 $bookSources 个"
                if (books > 0) parts += "书籍 $books 本"
                return if (parts.isEmpty()) "已恢复备份设置" else "已恢复：" + parts.joinToString(" · ")
            }
    }

    /** Peer-platform (iOS) native blobs preserved across mixed-OS WebDAV two-way syncs. */
    data class RemoteCarryover(
        val defaultsPlistBase64: String? = null,
        val pluginsIndexBase64: String? = null,
        val extraNovelFiles: Map<String, String> = emptyMap(),
        val extraPluginFiles: Map<String, Map<String, String>> = emptyMap(),
    )

    fun extractCarryover(rawData: ByteArray): RemoteCarryover? = runCatching {
        val obj = JSONObject(String(decodeArchive(rawData), Charsets.UTF_8))
        val plist = obj.optString("defaultsPlistBase64", "").takeIf { it.isNotEmpty() }
        val pluginsIndex = obj.optString("pluginsIndexBase64", "").takeIf { it.isNotEmpty() }
        val extraNovels = LinkedHashMap<String, String>()
        obj.optJSONObject("novelFiles")?.let { nf ->
            nf.keys().forEach { k ->
                if (isSafeRelativePath(k) && k != "novel-local.txt" && !k.startsWith("android-books/")) {
                    val v = nf.optString(k, "")
                    if (v.isNotEmpty()) extraNovels[k] = v
                }
            }
        }
        val extraPlugins = LinkedHashMap<String, Map<String, String>>()
        obj.optJSONObject("pluginFiles")?.let { pf ->
            pf.keys().forEach { dir ->
                if (!isSafeSingleName(dir)) return@forEach
                val filesObj = pf.optJSONObject(dir) ?: return@forEach
                val fileMap = LinkedHashMap<String, String>()
                filesObj.keys().forEach { name ->
                    if (isSafeSingleName(name)) {
                        val v = filesObj.optString(name, "")
                        if (v.isNotEmpty()) fileMap[name] = v
                    }
                }
                if (fileMap.isNotEmpty()) extraPlugins[dir] = fileMap
            }
        }
        RemoteCarryover(
            defaultsPlistBase64 = plist,
            pluginsIndexBase64 = pluginsIndex,
            extraNovelFiles = extraNovels,
            extraPluginFiles = extraPlugins,
        )
    }.getOrNull()

    private val gson = Gson()

    class BackupException(message: String) : Exception(message)

    fun isBackupData(data: ByteArray): Boolean {
        if (data.size >= BINARY_HEADER.size && BINARY_HEADER.indices.all { data[it] == BINARY_HEADER[it] }) return true
        if (data.isNotEmpty() && data[0] == '{'.code.toByte()) {
            val head = String(data, 0, minOf(data.size, 320), Charsets.UTF_8)
            return head.contains("\"$MAGIC_STRING\"")
        }
        return false
    }

    // ── Export ──────────────────────────────────────────────────────────────────────────────────────────

    suspend fun createBackupData(ctx: Context, preserving: RemoteCarryover? = null): ByteArray {
        val root = createBackupJson(ctx, preserving)
        return withContext(Dispatchers.IO) { encodeArchive(root.toString().toByteArray(Charsets.UTF_8)) }
    }

    /** 未压缩的归档 JSON；WebDAV 同步在上传前还要往里写删除记录（portable.configTombstones）。 */
    internal suspend fun createBackupJson(ctx: Context, preserving: RemoteCarryover? = null): JSONObject {
        val app = IdjApp.instance
        withContext(Dispatchers.Main.immediate) { app.library.flush() }
        app.tvbox.flushForBackup()

        val portable = withContext(Dispatchers.Main.immediate) { buildPortable(ctx, app) }
        val ver = runCatching { ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName }.getOrNull() ?: "1.6"

        return withContext(Dispatchers.IO) {
            val root = JSONObject()
            root.put("magic", MAGIC_STRING)
            root.put("version", 1)
            // Swift JSONDecoder default Date decoding expects seconds since 2001-01-01 (Apple reference date).
            root.put("createdAt", System.currentTimeMillis() / 1000.0 - 978307200.0)
            root.put("appVersion", ver)
            root.put("portable", portable)
            preserving?.defaultsPlistBase64?.takeIf { it.isNotEmpty() }?.let { root.put("defaultsPlistBase64", it) }
            preserving?.pluginsIndexBase64?.takeIf { it.isNotEmpty() }?.let { root.put("pluginsIndexBase64", it) }

            // 1. Android SharedPreferences lossless snapshot (strictly excluding WebDAV & Hongguo web credentials).
            val prefsObj = exportAndroidPrefs(ctx)
            root.put("androidPrefsBase64", b64(prefsObj.toString().toByteArray(Charsets.UTF_8)))

            // 2. Installed plugin files (bundle.idjplugin, storage.json, plus peer unpacked files for cross-platform stability)
            val pluginsRoot = File(ctx.filesDir, "plugins")
            val pluginFiles = JSONObject()
            pluginsRoot.listFiles()?.filter { it.isDirectory && isSafeSingleName(it.name) }?.sortedBy { it.name }?.forEach { dir ->
                val filesMap = JSONObject()
                preserving?.extraPluginFiles?.get(dir.name)?.entries?.sortedBy { it.key }?.forEach { (k, v) ->
                    if (isSafeSingleName(k) && k != "plugin.log") filesMap.put(k, v)
                }
                dir.listFiles()?.filter { it.isFile && it.name != "plugin.log" && isSafeSingleName(it.name) && it.length() <= (4 shl 20) }?.sortedBy { it.name }?.forEach { f ->
                    runCatching { filesMap.put(f.name, b64(f.readBytes())) }
                }
                if (filesMap.length() > 0) pluginFiles.put(dir.name, filesMap)
            }
            root.put("pluginFiles", pluginFiles)

            // 3. TVBox configs & local attachments (exact same layout keys as iOS: tvbox_store_v2.json, repos/*, local/*)
            val tvboxFiles = JSONObject()
            var tvboxBytes = 0
            val stateFile = File(ctx.filesDir, "tvbox_store_v2.json")
            if (stateFile.isFile && stateFile.length() <= (4 shl 20)) {
                runCatching {
                    val bytes = stateFile.readBytes()
                    tvboxFiles.put("tvbox_store_v2.json", b64(bytes))
                    tvboxBytes += bytes.size
                }
            }
            val tvboxRoot = File(ctx.filesDir, "tvbox")
            for (sub in listOf("repos", "local")) {
                val subDir = File(tvboxRoot, sub)
                subDir.listFiles()?.filter { it.isFile && isSafeSingleName(it.name) }?.forEach { f ->
                    val sz = f.length().toInt()
                    if (sz <= (8 shl 20) && tvboxBytes + sz <= (24 shl 20)) {
                        runCatching {
                            val bytes = f.readBytes()
                            tvboxFiles.put("$sub/${f.name}", b64(bytes))
                            tvboxBytes += bytes.size
                        }
                    }
                }
            }
            root.put("tvboxFiles", tvboxFiles)

            // 4. Legado book sources (stored as JSON array in SharedPreferences "novel" -> "sources")
            val novelSp = ctx.getSharedPreferences("novel", Context.MODE_PRIVATE)
            val rawSources = novelSp.getString("sources", null)
            if (!rawSources.isNullOrBlank() && rawSources != "[]") {
                val bytes = rawSources.toByteArray(Charsets.UTF_8)
                if (bytes.size <= (32 shl 20)) {
                    root.put("legadoSourcesBase64", b64(bytes))
                }
            }

            // 5. Local novel file + Android web novel shelf metadata (`novel-cache-v2/*/book.json`, skipping chapter bodies)
            val novelFiles = JSONObject()
            var novelBytes = 0
            val localTxt = File(ctx.filesDir, "novel-local.txt")
            if (localTxt.isFile && localTxt.length() <= (12 shl 20)) {
                runCatching {
                    val bytes = localTxt.readBytes()
                    novelFiles.put("novel-local.txt", b64(bytes))
                    novelBytes += bytes.size
                }
            }
            val novelCache = NovelCache(File(ctx.filesDir, "novel-cache-v2"))
            for ((dirName, bookJsonFile) in novelCache.listBookJsonFiles()) {
                if (!isSafeSingleName(dirName)) continue
                val sz = bookJsonFile.length().toInt()
                if (sz <= (4 shl 20) && novelBytes + sz <= (24 shl 20)) {
                    runCatching {
                        val bytes = bookJsonFile.readBytes()
                        novelFiles.put("android-books/$dirName/book.json", b64(bytes))
                        novelBytes += bytes.size
                    }
                }
            }
            // Carry over iOS local novel files untouched when syncing cross-platform.
            preserving?.extraNovelFiles?.forEach { (rel, b64Data) ->
                if (!novelFiles.has(rel) && isSafeRelativePath(rel)) {
                    novelFiles.put(rel, b64Data)
                }
            }
            root.put("novelFiles", novelFiles)

            root
        }
    }

    private fun toPortableTrackJson(t: MusicTrack): JSONObject = JSONObject()
        .put("id", t.id)
        .put("source", t.source.id)
        .put("sourceTrackId", t.sourceTrackId)
        .put("title", t.title)
        .put("artist", t.artist)
        .put("album", t.album)
        .put("coverURL", t.coverURL)
        .put("durationSec", t.duration)
        .put("qualityLabel", t.qualityLabel)
        .put("entitlement", when (t.entitlement) {
            MusicEntitlement.PREVIEW -> "preview"
            else -> "full"
        })
        .apply {
            t.streamURL?.let { put("streamURL", it) }
            t.artistId?.let { put("artistId", it) }
            t.albumId?.let { put("albumId", it) }
            t.extraMeta?.get("pluginId")?.let { put("pluginId", it) }
            t.extraMeta?.get("extraHash")?.let { put("extraHash", it) }
        }

    private fun fromPortableTrackJson(o: JSONObject): MusicTrack {
        val ent = when (o.optString("entitlement").lowercase()) {
            "preview" -> MusicEntitlement.PREVIEW.name
            "full" -> MusicEntitlement.FULL.name
            else -> MusicEntitlement.UNKNOWN.name
        }
        val extra = LinkedHashMap<String, String>()
        o.optString("pluginId").takeIf { it.isNotBlank() && it != "null" }?.let { extra["pluginId"] = it }
        o.optString("extraHash").takeIf { it.isNotBlank() && it != "null" }?.let { extra["extraHash"] = it }
        return MusicTrack(
            id = o.optString("id"),
            title = o.optString("title"),
            artist = o.optString("artist"),
            album = o.optString("album"),
            coverURL = o.optString("coverURL"),
            duration = o.optDouble("durationSec", 0.0),
            sourceId = o.optString("source", MusicSourceKind.NETEASE.id).lowercase(),
            sourceTrackId = o.optString("sourceTrackId"),
            streamURL = o.optString("streamURL").takeIf { it.isNotBlank() && it != "null" },
            qualityLabel = o.optString("qualityLabel", "SQ").ifBlank { "SQ" },
            entitlementName = ent,
            extraMeta = extra.takeIf { it.isNotEmpty() },
            artistId = o.optString("artistId").takeIf { it.isNotBlank() && it != "null" },
            albumId = o.optString("albumId").takeIf { it.isNotBlank() && it != "null" },
        )
    }

    private fun buildPortable(ctx: Context, app: IdjApp): JSONObject {
        val out = JSONObject()

        // Progress + LWW deletion tombstones
        val progArr = JSONArray()
        app.library.history.forEach { p ->
            progArr.put(JSONObject()
                .put("sid", LibraryStore.normalizePortableSid(p.seriesId))
                .put("title", p.title)
                .put("cover", p.cover)
                .put("epIndex", p.episodeIndex)
                .put("ep", p.episodeNumber)
                .put("sec", p.seconds)
                .put("dur", p.duration)
                .put("updatedAtMs", p.updatedAt)
                .put("epTitle", p.episodeTitle)
                .put("epGroup", p.episodeGroup))
        }
        out.put("progress", progArr)
        out.put("progressMeta", app.library.watchHistoryMeta().toJSON())

        // Favorites + LWW deletion tombstones
        val favArr = JSONArray()
        app.library.favorites.forEach { (sid, v) ->
            favArr.put(JSONObject()
                .put("sid", LibraryStore.normalizePortableSid(sid))
                .put("title", v.first)
                .put("cover", v.second)
                .put("updatedAtMs", v.third))
        }
        out.put("favorites", favArr)
        out.put("favoritesMeta", app.library.favoritesMeta().toJSON())

        // Search history + LWW deletion tombstones
        out.put("searchHistory", JSONArray(app.library.searchHistory.toList()))
        out.put("searchHistoryMeta", app.library.searchHistoryMeta().toJSON())

        // MacCMS sites
        out.put("cmsSites", JSONArray(app.cms.sites.map { it.toJSON() }))

        // Plugin subscriptions
        out.put("pluginSubscriptions", JSONArray(app.plugins.subscriptions.map { it.toJSON() }))

        // Portable plugin bundles (so iOS & Android can both install plugins seamlessly!)
        val pluginsRoot = File(ctx.filesDir, "plugins")
        val bundles = JSONArray()
        app.plugins.plugins.forEach { p ->
            val bundleFile = File(pluginsRoot, "${p.id}/bundle.idjplugin")
            val text = bundleFile.takeIf { it.isFile && it.length() <= (2 shl 20) }?.let { runCatching { it.readText() }.getOrNull() }
            if (!text.isNullOrBlank()) {
                val storageFile = File(pluginsRoot, "${p.id}/storage.json")
                val storage = storageFile.takeIf { it.isFile && it.length() <= (512 shl 10) }?.let { runCatching { it.readText() }.getOrNull() }
                val cookiesFile = File(pluginsRoot, "${p.id}/cookies.json")
                val cookiesArr = cookiesFile.takeIf { it.isFile && it.length() <= (512 shl 10) }?.let { f ->
                    runCatching { JSONArray(f.readText()) }.getOrNull()
                }
                bundles.put(JSONObject()
                    .put("id", p.id)
                    .put("enabled", p.enabled)
                    .put("origin", p.origin)
                    .put("bundleText", text)
                    .put("extraDomains", JSONArray(p.extraDomains))
                    .apply {
                        if (storage != null) put("storageJson", storage)
                        if (cookiesArr != null && cookiesArr.length() > 0) put("cookies", cookiesArr)
                    })
            }
        }
        out.put("pluginBundles", bundles)

        // Telegram channels
        out.put("tgChannels", JSONArray(app.tg.channels.map { it.toJSON() }))

        // Manga favorites (with tombstones) & progress (with tombstones)
        out.put("mangaFavorites", JSONArray(app.manga.favorites.map { it.json() }))
        out.put("mangaFavMeta", app.manga.favMeta().toJSON())
        out.put("mangaProgress", JSONArray(app.manga.recent.take(100).map { p ->
            JSONObject()
                .put("item", p.item.json())
                .put("chapterId", p.chapterId)
                .put("chapterTitle", p.chapterTitle)
                .put("page", p.page)
                .put("pages", p.pages)
                .put("updatedAtMs", p.at)
        }))
        out.put("mangaProgressMeta", app.manga.progressMeta().toJSON())

        // Novels: shelf books + per-book reading progress + readTime + deletion tombstones
        val novelSp = ctx.getSharedPreferences("novel", Context.MODE_PRIVATE)
        val novelCache = NovelCache(File(ctx.filesDir, "novel-cache-v2"))
        val savedBooks = runCatching { novelCache.books() }.getOrDefault(emptyList())
        val progMap = NovelProgressStore.readAll(novelSp)
        val lastObj = runCatching { JSONObject(novelSp.getString("last", "{}") ?: "{}") }.getOrDefault(JSONObject())
        val lastSrc = lastObj.optString("source")
        val lastUrl = lastObj.optString("url")
        val lastCh = lastObj.optInt("chapter", -1)

        val novelBooksArr = JSONArray()
        val novelProgArr = JSONArray()
        var chapterBudget = 24000
        for (saved in savedBooks) {
            val cKey = "web|${saved.source}|${saved.book.url}"
            val pKey = "${saved.source}|${saved.book.url}"
            val cover = saved.details?.cover?.takeIf { it.isNotBlank() } ?: saved.book.cover
            val author = saved.details?.author?.takeIf { it.isNotBlank() } ?: saved.book.author
            val bJson = JSONObject()
                .put("key", cKey)
                .put("title", saved.book.name)
                .put("format", "web")
                .put("sourceURL", saved.source)
                .put("bookURL", saved.book.url)
                .put("tocURL", saved.book.url)
                .put("addedAtMs", saved.addedAt)
            if (author.isNotBlank()) bJson.put("author", author)
            if (cover.isNotBlank()) bJson.put("coverURL", cover)
            if (saved.chapters.isNotEmpty() && chapterBudget > 0) {
                val count = minOf(saved.chapters.size, chapterBudget)
                chapterBudget -= count
                val chArr = JSONArray()
                for (i in 0 until count) {
                    val ch = saved.chapters[i]
                    chArr.put(JSONObject().put("title", ch.title).put("url", ch.url))
                }
                bJson.put("chapters", chArr)
            }
            novelBooksArr.put(bJson)

            val rec = progMap[pKey]
            val readTimeMs = novelSp.getLong("reader.time.$pKey", 0L)
            if (rec != null || (saved.source == lastSrc && saved.book.url == lastUrl && lastCh >= 0) || readTimeMs > 0L) {
                val ch = rec?.chapter ?: if (saved.source == lastSrc && saved.book.url == lastUrl && lastCh >= 0) lastCh else 0
                val off = rec?.offset ?: novelSp.getInt("reader.offset.$pKey.$ch", 0)
                val ts = rec?.updatedAt?.takeIf { it > 0L } ?: saved.addedAt.takeIf { it > 0L } ?: System.currentTimeMillis()
                val chTitle = rec?.chapterTitle?.takeIf { it.isNotBlank() } ?: saved.chapters.getOrNull(ch)?.title.orEmpty()
                val pJson = JSONObject()
                    .put("key", cKey)
                    .put("chapter", ch)
                    .put("offset", off)
                    .put("updatedAtMs", ts)
                if (chTitle.isNotBlank()) pJson.put("chapterTitle", chTitle)
                if (readTimeMs > 0L) pJson.put("readTimeSec", readTimeMs / 1000.0)
                novelProgArr.put(pJson)
            }
        }
        out.put("novelBooks", novelBooksArr)
        out.put("novelProgress", novelProgArr)
        val delBooks = NovelProgressStore.readDeletedBooks(novelSp)
        out.put("novelMeta", JSONObject().put("deletedBooks", JSONObject().apply { delBooks.forEach { (k, v) -> put(k, v) } }))

        // Legado replace rules
        val replaceRules = LegadoReplaceStore.all()
        if (replaceRules.isNotEmpty()) {
            out.put("legadoReplaceRulesJson", LegadoReplaceStore.exportJson())
        }

        // Legado source login state + cookies
        val legadoStates = LegadoLogin.exportAuthStatesForSync()
        val legadoCookies = LegadoCookies.snapshotAll()
        if (legadoStates.isNotEmpty() || legadoCookies.isNotEmpty()) {
            val authObj = JSONObject()
            if (legadoStates.isNotEmpty()) {
                val stObj = JSONObject()
                for ((src, m) in legadoStates) {
                    val sItem = JSONObject()
                    m["loginInfo"]?.takeIf { it.isNotBlank() }?.let { sItem.put("loginInfo", it) }
                    m["loginHeader"]?.takeIf { it.isNotBlank() }?.let { sItem.put("loginHeader", it) }
                    m["webLogin"]?.takeIf { it.isNotBlank() }?.let { sItem.put("webLogin", it) }
                    m["_updatedAtMs"]?.toLongOrNull()?.takeIf { it > 0L }?.let { sItem.put("updatedAtMs", it) }
                    m["_loggedOutAtMs"]?.toLongOrNull()?.takeIf { it > 0L }?.let { sItem.put("loggedOutAtMs", it) }
                    if (sItem.length() > 0) stObj.put(src, sItem)
                }
                if (stObj.length() > 0) authObj.put("states", stObj)
            }
            if (legadoCookies.isNotEmpty()) {
                val cArr = JSONArray()
                for (c in legadoCookies) {
                    val co = JSONObject()
                        .put("name", c.name)
                        .put("value", c.value)
                        .put("domain", c.domain)
                        .put("path", c.path)
                        .put("secure", c.secure)
                    c.expiresMs?.let { co.put("expiresMs", it) }
                    cArr.put(co)
                }
                authObj.put("cookies", cArr)
            }
            out.put("legadoAuth", authObj)
        }

        // Music (favorites, recents, playlists, NAS, account logins/cookies, LX custom sources)
        val ms = app.musicStore
        val lx = app.lxMusicStore
        val musicObj = JSONObject()
        musicObj.put("favorites", JSONArray(ms.favorites.map(::toPortableTrackJson)))
        musicObj.put("recents", JSONArray(ms.recents.map(::toPortableTrackJson)))
        musicObj.put("playlists", JSONArray(ms.playlists.map { pl ->
            JSONObject()
                .put("id", pl.id)
                .put("name", pl.name)
                .put("subtitle", pl.subtitle)
                .put("createdAtMs", pl.createdAtMs)
                .put("coverURL", pl.coverURL)
                .put("tracks", JSONArray(pl.tracks.map(::toPortableTrackJson)))
        }))
        musicObj.put("nasConfigs", JSONArray(ms.nasConfigs.map { n ->
            JSONObject()
                .put("id", n.id)
                .put("kind", n.kind.id)
                .put("name", n.name)
                .put("serverURL", n.serverURL)
                .put("username", n.username)
                .put("password", n.passwordOrToken)
                .put("enabled", n.enabled)
        }))
        musicObj.put("sources", JSONArray(ms.sourcePrefs.map { s ->
            JSONObject()
                .put("id", s.id)
                .put("kind", s.kind.id)
                .put("enabled", s.enabled)
                .apply {
                    s.customCookie?.takeIf { it.isNotBlank() }?.let { put("customCookie", it) }
                    s.accountNickname?.takeIf { it.isNotBlank() }?.let { put("accountNickname", it) }
                    s.accountAvatarURL?.takeIf { it.isNotBlank() }?.let { put("accountAvatarURL", it) }
                    ms.syncMeta.sourceUpdatedAt[s.kind.id]?.takeIf { it > 0L }?.let { put("updatedAtMs", it) }
                    ms.syncMeta.sourceLoggedOutAt[s.kind.id]?.takeIf { it > 0L }?.let { put("loggedOutAtMs", it) }
                }
        }))
        musicObj.put("syncMeta", runCatching { JSONObject(gson.toJson(ms.syncMeta)) }.getOrDefault(JSONObject()))
        musicObj.put("lxSources", JSONArray(lx.sources.map { item ->
            JSONObject()
                .put("id", item.id)
                .put("name", item.name)
                .put("description", item.description)
                .put("version", item.version)
                .put("author", item.author)
                .put("homepage", item.homepage)
                .apply { item.sourceURL?.let { put("sourceURL", it) } }
                .put("script", item.script)
                .put("enabled", item.enabled)
                .put("sources", JSONObject().apply {
                    item.sources.forEach { (pk, pl) ->
                        put(pk, JSONObject().put("name", pl.name).put("type", pl.type).put("actions", JSONArray(pl.actions)).put("qualitys", JSONArray(pl.qualitys)))
                    }
                })
                .put("addedAtMs", item.addedAt)
        }))
        musicObj.put("preferLXSource", lx.preferLXSource)
        val mf = app.musicFreeStore
        if (mf.plugins.isNotEmpty()) {
            musicObj.put("musicFreePlugins", JSONArray(mf.plugins.map { item ->
                JSONObject()
                    .put("id", item.id)
                    .put("name", item.name)
                    .put("version", item.version)
                    .put("author", item.author)
                    .apply {
                        item.srcUrl?.let { put("srcUrl", it) }
                        item.sourceURL?.let { put("sourceURL", it) }
                    }
                    .put("script", item.script)
                    .put("enabled", item.enabled)
                    .put("capabilities", JSONArray(item.capabilities))
                    .put("supportedSearchType", JSONArray(item.supportedSearchType))
                    .put("addedAtMs", item.addedAt)
            }))
        }
        if (mf.subscriptions.isNotEmpty()) {
            musicObj.put("musicFreeSubscriptions", JSONArray(mf.subscriptions.map { sub ->
                JSONObject()
                    .put("id", sub.id)
                    .put("url", sub.url)
                    .put("name", sub.name)
                    .put("updatedAtMs", sub.updatedAt)
                    .put("pluginCount", sub.pluginCount)
            }))
        }
        out.put("music", musicObj)

        // Hongguo Web Account login state + cookies
        app.hgWebAccount.exportPortableAuthJson()?.let { out.put("hongguoAccount", it) }

        // Content filter word lists
        if (app.contentFilter.updatedAtMs > 0L) {
            out.put(
                "contentFilter",
                JSONObject()
                    .put("cjk", JSONArray(app.contentFilter.cjk))
                    .put("latin", JSONArray(app.contentFilter.latin))
                    .put("nonConsent", JSONArray(app.contentFilter.nonConsent))
                    .put("updatedAtMs", app.contentFilter.updatedAtMs),
            )
        }

        // Generic plugin login account profiles
        if (app.pluginAccounts.profiles.isNotEmpty()) {
            val accts = JSONObject()
            app.pluginAccounts.profiles.forEach { (pid, prof) ->
                accts.put(pid, JSONObject()
                    .put("id", prof.id)
                    .put("nickname", prof.nickname)
                    .put("avatarURL", prof.avatarUrl)
                    .put("subtitle", prof.subtitle))
            }
            out.put("pluginAccounts", accts)
        }

        // Home ordering, folded sources & feature tab switches
        val st = app.settings
        // 排序、隐藏、别名、置顶为空时也导出空值：三方合并要靠它区分「全部取消」和「对端没导出」
        out.put("homePrefs", JSONObject().apply {
            put("homeOrder", JSONArray(st.homeOrder))
            put("homeHidden", JSONArray(st.homeHidden.sorted()))
            if (st.homeFolders.isNotEmpty()) {
                val fArr = JSONArray()
                for (f in st.homeFolders) {
                    fArr.put(JSONObject()
                        .put("id", f.id)
                        .put("name", f.name)
                        .put("icon", f.icon)
                        .put("sourceKeys", JSONArray(f.sourceKeys))
                        .put("lastActiveKey", f.lastActiveKey ?: "")
                        .put("locked", f.locked))
                }
                put("homeFolders", fArr)
            }
            val aObj = JSONObject()
            st.homeAliases.forEach { (k, v) -> aObj.put(k, v) }
            put("homeAliases", aObj)
            put("pinnedSearchSources", JSONArray(st.pinnedSearchSources))
            put("showChannelsTab", st.showChannelsTab)
            put("showMangaTab", st.showMangaTab)
            put("showNovelTab", st.showNovelTab)
            put("showMusicTab", st.showMusicTab)
            put("showTVBoxTab", st.showTVBoxTab)
            put("enableCMS", st.enableCMS)
        })

        out.put("adultUnlocked", app.cms.adultUnlocked)
        out.put("adStripEnabled", app.settings.adStripEnabled)
        return out
    }

    // ── Restore (Smart Merge) ───────────────────────────────────────────────────────────────────────────

    suspend fun restore(ctx: Context, rawData: ByteArray): RestoreSummary {
        val parsed = withContext(Dispatchers.IO) { parseArchive(rawData) }
        return restore(ctx, parsed)
    }

    /** 解压并校验归档，返回其 JSON。 */
    internal fun parseArchive(rawData: ByteArray): JSONObject {
        if (!isBackupData(rawData)) throw BackupException("不是有效的 i短剧 备份文件（.idjbackup）")
        val obj = runCatching { JSONObject(String(decodeArchive(rawData), Charsets.UTF_8)) }.getOrNull()
            ?: throw BackupException("备份文件已损坏或版本不受支持")
        if (obj.optString("magic") != MAGIC_STRING) throw BackupException("不是有效的 i短剧 备份文件（.idjbackup）")
        return obj
    }

    /** 恢复已解析的归档；WebDAV 同步传入写回了合并结果的 R'。 */
    internal suspend fun restore(ctx: Context, parsed: JSONObject): RestoreSummary {
        val app = IdjApp.instance
        // 恢复前的首页结构：收尾时比对，只有真的变了才重建首页缓存。主线程只读状态，文件摘要走 IO。
        homeRefreshGate.begin(homeFingerprint(app))
        withContext(Dispatchers.Main.immediate) { app.library.flush() }
        app.tvbox.flushForBackup()

        val pulled = ArrayList<WatchProgress>()
        val root = withContext(Dispatchers.IO) {
            val obj = parsed

            // 1. Restore Android native SharedPreferences (smart-merged!)
            val androidPrefsB64 = obj.optString("androidPrefsBase64", "")
            if (androidPrefsB64.isNotEmpty()) {
                runCatching {
                    val prefsJson = JSONObject(String(unb64(androidPrefsB64), Charsets.UTF_8))
                    mergeAndroidPrefs(ctx, prefsJson)
                }
            }

            // 2. Restore plugin directories (native Android bundle.idjplugin OR reconstructed from iOS manifest.json + entry.js)
            val pluginsRoot = File(ctx.filesDir, "plugins")
            val pluginFiles = obj.optJSONObject("pluginFiles")
            val reconstructedBundles = ArrayList<Triple<String, String, String>>() // id, bundleText, storageJson?
            if (pluginFiles != null) {
                val keys = pluginFiles.keys()
                while (keys.hasNext()) {
                    val dirName = keys.next()
                    if (!isSafeSingleName(dirName)) continue
                    val filesMap = pluginFiles.optJSONObject(dirName) ?: continue
                    val targetDir = File(pluginsRoot, dirName)
                    targetDir.mkdirs()
                    var hasBundle = false
                    var manifestText: String? = null
                    val jsFiles = HashMap<String, String>()
                    val fKeys = filesMap.keys()
                    while (fKeys.hasNext()) {
                        val fileName = fKeys.next()
                        if (!isSafeSingleName(fileName)) continue
                        val bytes = runCatching { unb64(filesMap.optString(fileName)) }.getOrNull() ?: continue
                        writeAtomic(File(targetDir, fileName), bytes)
                        if (fileName == "bundle.idjplugin") hasBundle = true
                        else if (fileName == "manifest.json") manifestText = String(bytes, Charsets.UTF_8)
                        else if (fileName.endsWith(".js")) jsFiles[fileName] = String(bytes, Charsets.UTF_8)
                    }
                    // Cross-platform bridge: if archive came from iOS (manifest.json + entry.js), synthesize bundle.idjplugin!
                    if (!hasBundle && manifestText != null) {
                        val mObj = runCatching { JSONObject(manifestText) }.getOrNull()
                        val entry = mObj?.optString("entry").orEmpty()
                        val js = jsFiles[entry] ?: jsFiles.values.firstOrNull()
                        if (js != null) {
                            runCatching {
                                val bundled = PluginSubscription.bundleFromManifest(manifestText, js)
                                writeAtomic(File(targetDir, "bundle.idjplugin"), bundled.toByteArray(Charsets.UTF_8))
                                reconstructedBundles += Triple(mObj?.optString("id").orEmpty().ifEmpty { dirName }, bundled, "")
                            }
                        }
                    }
                }
            }

            // 3. Restore TVBox files & smart-merge tvbox_store_v2.json
            val tvboxFiles = obj.optJSONObject("tvboxFiles")
            if (tvboxFiles != null && tvboxFiles.length() > 0) {
                val tvboxRoot = File(ctx.filesDir, "tvbox")
                tvboxRoot.mkdirs()
                val keys = tvboxFiles.keys()
                while (keys.hasNext()) {
                    val rel = keys.next()
                    if (rel == "tvbox_store_v2.json" || !isSafeRelativePath(rel)) continue
                    val bytes = runCatching { unb64(tvboxFiles.optString(rel)) }.getOrNull() ?: continue
                    val dest = File(tvboxRoot, rel)
                    dest.parentFile?.mkdirs()
                    writeAtomic(dest, bytes)
                }
                val stateB64 = tvboxFiles.optString("tvbox_store_v2.json", "")
                if (stateB64.isNotEmpty()) {
                    runCatching {
                        val incBytes = unb64(stateB64)
                        val stateFile = File(ctx.filesDir, "tvbox_store_v2.json")
                        val incObj = LenientJson.objectOrNull(String(incBytes, Charsets.UTF_8))
                        val curObj = stateFile.takeIf { it.isFile }?.let { f -> LenientJson.objectOrNull(f.readText()) }
                        if (curObj != null && incObj != null) {
                            val curState = TVBoxState.fromJSON(curObj)
                            val incState = TVBoxState.fromJSON(incObj)
                            val incRepoIds = incState.repos.map { it.id }.toHashSet()
                            val mergedRepos = incState.repos + curState.repos.filterNot { it.id in incRepoIds }
                            val incDepotIds = incState.depots.map { it.id }.toHashSet()
                            val mergedDepots = incState.depots + curState.depots.filterNot { it.id in incDepotIds }
                            val mergedFavs = (incState.favorites + curState.favorites).distinct()
                            val mergedLastSite = curState.lastSite + incState.lastSite
                            val mergedLastLive = curState.lastLive + incState.lastLive
                            val mergedAliases = curState.aliases + incState.aliases
                            val mergedUnlocked = LinkedHashMap<String, Set<String>>(curState.unlocked)
                            incState.unlocked.forEach { (k, v) -> mergedUnlocked[k] = (mergedUnlocked[k].orEmpty() + v) }
                            // 以本机为底：局域网桥接开关、配对码、测速结果只属于本机；其余配置取云端（同步时已是三方合并结果）
                            val merged = curState.copy(
                                allowLan = incState.allowLan,
                                doh = incState.doh,
                                active = incState.active.ifEmpty { curState.active },
                                repos = mergedRepos,
                                depots = mergedDepots,
                                favorites = mergedFavs,
                                lastSite = mergedLastSite,
                                lastLive = mergedLastLive,
                                aliases = mergedAliases,
                                unlocked = mergedUnlocked,
                            )
                            writeAtomic(stateFile, merged.toJSON().toString().toByteArray(Charsets.UTF_8))
                        } else {
                            writeAtomic(stateFile, incBytes)
                        }
                    }
                }
            }

            // 4. Restore Legado book sources (smart-merged by bookSourceUrl / sourceUrl)
            val legadoB64 = obj.optString("legadoSourcesBase64", "")
            if (legadoB64.isNotEmpty()) {
                runCatching {
                    val incText = String(unb64(legadoB64), Charsets.UTF_8)
                    mergeLegadoSources(ctx, incText)
                }
            }

            // 5. Restore local novel file & merge Android web novel shelf metadata (`android-books/*/book.json`)
            val novelFiles = obj.optJSONObject("novelFiles")
            val localB64 = novelFiles?.optString("novel-local.txt", "").orEmpty()
            if (localB64.isNotEmpty()) {
                val dest = File(ctx.filesDir, "novel-local.txt")
                if (!dest.exists()) {
                    runCatching { writeAtomic(dest, unb64(localB64)) }
                }
            }
            if (novelFiles != null) {
                val novelCache = NovelCache(File(ctx.filesDir, "novel-cache-v2"))
                val nfKeys = novelFiles.keys()
                while (nfKeys.hasNext()) {
                    val rel = nfKeys.next()
                    if (rel.startsWith("android-books/") && rel.endsWith("/book.json") && isSafeRelativePath(rel)) {
                        val b64Data = novelFiles.optString(rel, "")
                        if (b64Data.isNotEmpty()) {
                            runCatching { novelCache.mergeBookJson(String(unb64(b64Data), Charsets.UTF_8)) }
                        }
                    }
                }
            }

            // 6. Install any reconstructed or portable plugin bundles onto disk + index
            val portable = obj.optJSONObject("portable")
            val portableBundles = portable?.optJSONArray("pluginBundles")
            if (portableBundles != null) {
                for (i in 0 until portableBundles.length()) {
                    val bObj = portableBundles.optJSONObject(i) ?: continue
                    val bundleText = bObj.optString("bundleText")
                    if (bundleText.isBlank()) continue
                    val id = bObj.optString("id")
                    val enabled = bObj.optBoolean("enabled", true)
                    val origin = bObj.optString("origin", "同步")
                    val storageJson = bObj.optString("storageJson", "")
                    runCatching {
                        val parsed = PluginBundle.parse(bundleText)
                        val pid = id.ifEmpty { parsed.manifest.id }
                        val dir = File(pluginsRoot, pid).apply { mkdirs() }
                        writeAtomic(File(dir, "bundle.idjplugin"), bundleText.toByteArray(Charsets.UTF_8))
                        if (storageJson.isNotEmpty()) {
                            writeAtomic(File(dir, "storage.json"), storageJson.toByteArray(Charsets.UTF_8))
                        }
                        bObj.optJSONArray("cookies")?.takeIf { it.length() > 0 }?.let { incCookies ->
                            mergePluginCookiesFile(File(dir, "cookies.json"), incCookies)
                        }
                        val incExtraDomains = bObj.optJSONArray("extraDomains")?.let { arr ->
                            (0 until arr.length()).mapNotNull { idx ->
                                DomainRule.parse(arr.optString(idx))?.text
                            }.distinct()
                        }
                        upsertPluginIndex(ctx, parsed, enabled, origin, incExtraDomains)
                    }
                }
            }
            for ((_, bundleText, _) in reconstructedBundles) {
                runCatching {
                    val parsed = PluginBundle.parse(bundleText)
                    upsertPluginIndex(ctx, parsed, true, "同步", null)
                }
            }

            obj
        }

        // 7. Reload all live stores on Main thread and merge portable payload (handles iOS -> Android & Android -> Android sync!).
        withContext(Dispatchers.Main.immediate) {
            app.plugins.reloadFromDisk()
            app.pluginAccounts.reloadFromPrefs()
            app.cms.reloadFromPrefs()
            app.library.reloadFromPrefs()
            app.manga.reloadFromPrefs()
            app.tg.reloadFromPrefs()
            app.settings.reloadFromPrefs()
            app.musicStore.reloadFromPrefs()
            app.lxMusicStore.reloadFromDisk()
            app.musicFreeStore.reloadFromDisk()
            app.contentFilter.reloadFromPrefs()
            root.optJSONObject("portable")?.let { pulled.addAll(mergePortable(ctx, app, it)) }
            NovelSyncBus.notifySynced()
        }
        // 首页结构没变就什么都不清：否则榜单被清空、而首页的加载副作用不会重跑，会一直卡在加载态。
        applyHomeRestore(app)
        app.tvbox.reloadFromDisk()

        val bookSourcesCount = runCatching {
            JSONArray(ctx.getSharedPreferences("novel", Context.MODE_PRIVATE).getString("sources", "[]")).length()
        }.getOrDefault(0)
        val booksCount = runCatching {
            NovelCache(File(ctx.filesDir, "novel-cache-v2")).books().size +
                if (File(ctx.filesDir, "novel-local.txt").exists()) 1 else 0
        }.getOrDefault(0)

        return withContext(Dispatchers.Main.immediate) {
            RestoreSummary(
                plugins = app.plugins.plugins.size,
                cmsSites = app.cms.sites.size,
                favorites = app.library.favorites.size,
                history = app.library.history.size,
                bookSources = bookSourcesCount,
                books = booksCount,
                pulled = pulled.toList(),
            )
        }
    }

    /** 首页结构指纹：状态快照在主线程读，插件脚本摘要交给 IO 线程，主线程不做文件 I/O。 */
    private suspend fun homeFingerprint(app: IdjApp): HomeFingerprint =
        withContext(Dispatchers.Main.immediate) { HomeStateSnapshot.of(app) }.toFingerprint(app.filesDir)

    /** 恢复收尾：首页结构真的变了才重建缓存并通知首页重载；没有实际变更时首页完全不动。 */
    private suspend fun applyHomeRestore(app: IdjApp) {
        homeRefreshGate.applyRestore(homeFingerprint(app)) {
            withContext(Dispatchers.Main.immediate) { resetHomeCaches() }
        }
    }

    /** 一起清掉依赖首页结构的派生缓存（榜单、插件首页分类、搜索热词、剧星榜），最后推进修订号让首页重载。 */
    private fun resetHomeCaches() {
        BoardCache.clearAll()
        PluginEditorialCache.categories.clear()
        PluginEditorialCache.selectedTab.clear()
        clearSearchHotCache()
        invalidateActorRanking()
        HomeCacheRevision.bump()
    }

    private fun mergePluginCookiesFile(file: File, incArr: JSONArray) {
        val byKey = LinkedHashMap<String, JSONObject>()
        val now = System.currentTimeMillis()
        fun absorb(arr: JSONArray) {
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val name = o.optString("name").trim()
                val domain = o.optString("domain").trim().lowercase()
                if (name.isEmpty() || domain.isEmpty()) continue
                val exp = o.optLong("expiresMs", o.optLong("expiresAt", now + 30L * 24 * 3600_000L))
                if (exp in 1..now) continue
                val path = o.optString("path", "/").ifBlank { "/" }
                val normalized = JSONObject()
                    .put("name", name)
                    .put("value", o.optString("value"))
                    .put("domain", domain)
                    .put("path", path)
                    .put("secure", o.optBoolean("secure", false))
                    .put("httpOnly", o.optBoolean("httpOnly", false))
                    .put("hostOnly", o.optBoolean("hostOnly", false))
                    .put("expiresMs", if (exp <= 0L) (now + 30L * 24 * 3600_000L) else exp)
                byKey["$domain|$path|$name"] = normalized
            }
        }
        if (file.isFile) {
            runCatching { absorb(JSONArray(file.readText())) }
        }
        absorb(incArr)
        if (byKey.isNotEmpty()) {
            val out = JSONArray()
            byKey.values.forEach { out.put(it) }
            writeAtomic(file, out.toString().toByteArray(Charsets.UTF_8))
        }
    }

    private fun upsertPluginIndex(
        ctx: Context,
        bundle: PluginBundle,
        enabled: Boolean,
        origin: String,
        incomingExtraDomains: List<String>? = null,
    ) {
        val sp = ctx.getSharedPreferences("idj", Context.MODE_PRIVATE)
        val arr = runCatching { JSONArray(sp.getString(PluginStore.KEY, "[]")) }.getOrDefault(JSONArray())
        val list = ArrayList<PluginStore.Installed>()
        for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { list += PluginStore.Installed.of(it) }
        val m = bundle.manifest
        val idx = list.indexOfFirst { it.id == m.id }
        val prevExtra = if (idx >= 0) list[idx].extraDomains else emptyList()
        val mergedExtra = incomingExtraDomains ?: prevExtra
        val rec = PluginStore.Installed(m.id, m.name, m.typeRaw, m.adult, m.version, enabled, origin, mergedExtra)
        if (idx >= 0) list[idx] = rec else list += rec
        sp.edit().putString(PluginStore.KEY, JSONArray(list.map { it.toJSON() }).toString()).commit()
    }

    /** 合并便携数据；返回这次从云端真正拉下来的进度（合并后仍在资料库里的远端更新记录）。 */
    private fun mergePortable(ctx: Context, app: IdjApp, portable: JSONObject): List<WatchProgress> {
        // Watch progress + LWW deletion tombstones
        val progList = ArrayList<WatchProgress>()
        portable.optJSONArray("progress")?.let { arr ->
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val sid = LibraryStore.normalizePortableSid(o.optString("sid"))
                if (sid.isEmpty()) continue
                progList += WatchProgress(
                    seriesId = sid,
                    title = o.optString("title"),
                    cover = o.optString("cover"),
                    episodeIndex = o.optInt("epIndex", 0),
                    episodeNumber = o.optInt("ep", 1),
                    seconds = o.optDouble("sec", 0.0),
                    duration = o.optDouble("dur", 0.0),
                    updatedAt = o.optLong("updatedAtMs", System.currentTimeMillis()),
                    episodeTitle = o.optString("epTitle"),
                    episodeGroup = o.optString("epGroup"),
                )
            }
        }
        val progMeta = WatchHistoryMeta.fromJSON(portable.optJSONObject("progressMeta"))

        // Favorites + LWW deletion tombstones
        val favList = ArrayList<Triple<String, Pair<String, String>, Long>>()
        portable.optJSONArray("favorites")?.let { arr ->
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val sid = LibraryStore.normalizePortableSid(o.optString("sid"))
                if (sid.isEmpty()) continue
                favList += Triple(sid, o.optString("title") to o.optString("cover"), o.optLong("updatedAtMs", System.currentTimeMillis()))
            }
        }
        val favMeta = FavoritesMeta.fromJSON(portable.optJSONObject("favoritesMeta"))

        // Search history + tombstones
        val searchList = ArrayList<String>()
        portable.optJSONArray("searchHistory")?.let { arr ->
            for (i in 0 until arr.length()) arr.optString(i).takeIf { it.isNotBlank() }?.let { searchList += it }
        }
        val searchMeta = SearchHistoryMeta.fromJSON(portable.optJSONObject("searchHistoryMeta"))
        val localBefore = app.library.history.associate { it.seriesId to it.updatedAt }
        val pulledIds = progList.filter { r -> r.updatedAt > (localBefore[r.seriesId] ?: Long.MIN_VALUE) }.map { it.seriesId }.toHashSet()
        if (progList.isNotEmpty() || progMeta.clearedAt > 0L || progMeta.deleted.isNotEmpty() ||
            favList.isNotEmpty() || favMeta.clearedAt > 0L || favMeta.deleted.isNotEmpty() ||
            searchList.isNotEmpty() || searchMeta.clearedAt > 0L || searchMeta.deleted.isNotEmpty()
        ) {
            app.library.mergePortable(progList, favList, searchList, searchMeta, progMeta, favMeta)
        }
        val pulled = app.library.history.filter { it.seriesId in pulledIds }

        // MacCMS sites
        portable.optJSONArray("cmsSites")?.let { arr ->
            val sites = (0 until arr.length()).mapNotNull { arr.optJSONObject(it)?.let(CMSSite::fromJSON) }.filter { it.key.isNotEmpty() && it.api.isNotEmpty() }
            if (sites.isNotEmpty()) app.cms.mergeSites(sites)
        }

        // Plugin subscriptions
        portable.optJSONArray("pluginSubscriptions")?.let { arr ->
            val curUrls = app.plugins.subscriptions.map { it.url }.toHashSet()
            var changed = false
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                runCatching { PluginSubscription.fromJSON(o) }.getOrNull()?.let { sub ->
                    if (sub.url.isNotEmpty() && curUrls.add(sub.url)) {
                        app.plugins.subscriptions.add(sub)
                        changed = true
                    }
                }
            }
            if (changed) {
                app.getSharedPreferences("idj", Context.MODE_PRIVATE).edit()
                    .putString(PluginStore.SUBS, JSONArray(app.plugins.subscriptions.map { it.toJSON() }).toString()).apply()
            }
        }

        // TG channels
        portable.optJSONArray("tgChannels")?.let { arr ->
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val u = o.optString("username").ifEmpty { o.optString("id") }
                if (u.isNotBlank()) app.tg.add(u, o.optBoolean("isAdult", false))
            }
        }

        // Manga favorites (with tombstones) & progress
        val incMangaFavs = ArrayList<MangaItem>()
        portable.optJSONArray("mangaFavorites")?.let { arr ->
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                runCatching { MangaItem.from(o) }.getOrNull()?.let { incMangaFavs += it }
            }
        }
        val incMangaFavMeta = MangaStore.FavMeta.fromJSON(portable.optJSONObject("mangaFavMeta"))
        if (incMangaFavs.isNotEmpty() || incMangaFavMeta.deleted.isNotEmpty()) {
            app.manga.mergePortableFavorites(incMangaFavs, incMangaFavMeta)
        }
        val incMangaProg = ArrayList<MangaStore.Progress>()
        portable.optJSONArray("mangaProgress")?.let { arr ->
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val itemObj = o.optJSONObject("item") ?: continue
                val item = runCatching { MangaItem.from(itemObj) }.getOrNull() ?: continue
                incMangaProg += MangaStore.Progress(
                    item, o.optString("chapterId"), o.optString("chapterTitle"),
                    o.optInt("page"), o.optInt("pages"), o.optLong("updatedAtMs", 0L),
                )
            }
        }
        val incMangaProgMeta = MangaStore.ProgressMeta.fromJSON(portable.optJSONObject("mangaProgressMeta"))
        if (incMangaProg.isNotEmpty() || incMangaProgMeta.deleted.isNotEmpty()) {
            app.manga.mergePortableProgress(incMangaProg, incMangaProgMeta)
        }

        // Novels: cross-platform shelf books + per-book reading progress + readTime + deletion tombstones
        val incNovelBooks = portable.optJSONArray("novelBooks")
        val incNovelProg = portable.optJSONArray("novelProgress")
        val incNovelMeta = portable.optJSONObject("novelMeta")
        if (incNovelBooks != null || incNovelProg != null || incNovelMeta != null) {
            mergePortableNovels(ctx, incNovelBooks, incNovelProg, incNovelMeta)
        }

        // Legado replace rules
        portable.optString("legadoReplaceRulesJson", "").takeIf { it.isNotBlank() }?.let { raw ->
            runCatching { LegadoReplaceStore.importJson(raw) }
        }

        // Legado source login auth & cookies
        portable.optJSONObject("legadoAuth")?.let { authObj ->
            authObj.optJSONObject("states")?.let { statesObj ->
                val mapped = LinkedHashMap<String, Map<String, String>>()
                statesObj.keys().forEach { src ->
                    val s = statesObj.optJSONObject(src) ?: return@forEach
                    val m = LinkedHashMap<String, String>()
                    s.optString("loginInfo").takeIf { it.isNotBlank() && it != "null" }?.let { m["loginInfo"] = it }
                    s.optString("loginHeader").takeIf { it.isNotBlank() && it != "null" }?.let { m["loginHeader"] = it }
                    s.optString("webLogin").takeIf { it.isNotBlank() && it != "null" }?.let { m["webLogin"] = it }
                    s.optLong("updatedAtMs", 0L).takeIf { it > 0L }?.let { m["_updatedAtMs"] = it.toString() }
                    s.optLong("loggedOutAtMs", 0L).takeIf { it > 0L }?.let { m["_loggedOutAtMs"] = it.toString() }
                    if (m.isNotEmpty()) mapped[src] = m
                }
                if (mapped.isNotEmpty()) LegadoLogin.mergeAuthStatesFromSync(mapped)
            }
            authObj.optJSONArray("cookies")?.let { cArr ->
                val list = ArrayList<LegadoCookies.Stored>()
                for (i in 0 until cArr.length()) {
                    val c = cArr.optJSONObject(i) ?: continue
                    val name = c.optString("name")
                    val domain = c.optString("domain")
                    if (name.isBlank() || domain.isBlank()) continue
                    val exp = if (c.has("expiresMs") && !c.isNull("expiresMs")) c.optLong("expiresMs") else null
                    list += LegadoCookies.Stored(name, c.optString("value"), domain, c.optString("path", "/").ifBlank { "/" }, c.optBoolean("secure", false), exp)
                }
                if (list.isNotEmpty()) LegadoCookies.mergeStored(list)
            }
        }

        // Music (favorites, recents, playlists, NAS, account logins/cookies, LX custom sources)
        portable.optJSONObject("music")?.let { mObj ->
            val incFavs = ArrayList<MusicTrack>()
            mObj.optJSONArray("favorites")?.let { arr -> for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { incFavs += fromPortableTrackJson(it) } }
            val incRecs = ArrayList<MusicTrack>()
            mObj.optJSONArray("recents")?.let { arr -> for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { incRecs += fromPortableTrackJson(it) } }
            val incPls = ArrayList<MusicPlaylist>()
            mObj.optJSONArray("playlists")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val tracks = ArrayList<MusicTrack>()
                    o.optJSONArray("tracks")?.let { ta -> for (j in 0 until ta.length()) ta.optJSONObject(j)?.let { tracks += fromPortableTrackJson(it) } }
                    incPls += MusicPlaylist(
                        id = o.optString("id"),
                        name = o.optString("name"),
                        subtitle = o.optString("subtitle"),
                        coverURL = o.optString("coverURL"),
                        tracks = tracks,
                        createdAtMs = o.optLong("createdAtMs", System.currentTimeMillis()),
                    )
                }
            }
            val incNas = ArrayList<MusicNASConfig>()
            mObj.optJSONArray("nasConfigs")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    incNas += MusicNASConfig(
                        id = o.optString("id"),
                        kindId = o.optString("kind", MusicSourceKind.NAVIDROME.id).lowercase(),
                        name = o.optString("name"),
                        serverURL = o.optString("serverURL"),
                        username = o.optString("username"),
                        passwordOrToken = o.optString("password"),
                        enabled = o.optBoolean("enabled", true),
                    )
                }
            }
            val incMetaBase = mObj.optJSONObject("syncMeta")?.let { runCatching { gson.fromJson(it.toString(), MusicSyncMeta::class.java) }.getOrNull() } ?: MusicSyncMeta()
            val incSrcUpd = LinkedHashMap(incMetaBase.sourceUpdatedAt)
            val incSrcOut = LinkedHashMap(incMetaBase.sourceLoggedOutAt)
            val incSources = ArrayList<MusicSourcePref>()
            mObj.optJSONArray("sources")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val kId = o.optString("kind", MusicSourceKind.NETEASE.id).lowercase()
                    val cookie = o.optString("customCookie").takeIf { it.isNotBlank() && it != "null" }
                    val nick = o.optString("accountNickname").takeIf { it.isNotBlank() && it != "null" }
                    val avatar = o.optString("accountAvatarURL").takeIf { it.isNotBlank() && it != "null" }
                    o.optLong("updatedAtMs", 0L).takeIf { it > 0L }?.let { if (it > (incSrcUpd[kId] ?: 0L)) incSrcUpd[kId] = it }
                    o.optLong("loggedOutAtMs", 0L).takeIf { it > 0L }?.let { if (it > (incSrcOut[kId] ?: 0L)) incSrcOut[kId] = it }
                    incSources += MusicSourcePref(
                        id = o.optString("id", kId).ifBlank { kId },
                        kindId = kId,
                        enabled = o.optBoolean("enabled", true),
                        customCookie = cookie,
                        accountNickname = nick,
                        accountAvatarURL = avatar,
                    )
                }
            }
            val ms = app.musicStore
            val merged = MusicStore.mergeState(
                localFavs = ms.favorites,
                localRecents = ms.recents,
                localPlaylists = ms.playlists,
                localNas = ms.nasConfigs,
                localSources = ms.sourcePrefs,
                localMeta = ms.syncMeta,
                incomingFavs = incFavs,
                incomingRecents = incRecs,
                incomingPlaylists = incPls,
                incomingNas = incNas,
                incomingSources = incSources,
                incomingMeta = incMetaBase.copy(sourceUpdatedAt = incSrcUpd, sourceLoggedOutAt = incSrcOut),
            )
            ms.applyMergedState(merged)

            val lxList = ArrayList<LXMusicSourceConfig>()
            mObj.optJSONArray("lxSources")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val script = o.optString("script")
                    if (script.isBlank()) continue
                    val platforms = LinkedHashMap<String, LXDeclaredPlatform>()
                    o.optJSONObject("sources")?.let { sObj ->
                        sObj.keys().forEach { pk ->
                            val po = sObj.optJSONObject(pk) ?: return@forEach
                            val acts = po.optJSONArray("actions")?.let { a -> (0 until a.length()).map { a.optString(it) } } ?: listOf("musicUrl")
                            val quals = po.optJSONArray("qualitys")?.let { a -> (0 until a.length()).map { a.optString(it) } } ?: listOf("128k", "320k")
                            platforms[pk] = LXDeclaredPlatform(po.optString("name", pk), po.optString("type", "music"), acts, quals)
                        }
                    }
                    lxList += LXMusicSourceConfig(
                        id = o.optString("id").ifBlank { java.util.UUID.randomUUID().toString() },
                        name = o.optString("name", "洛雪自定义音源"),
                        description = o.optString("description"),
                        version = o.optString("version", "1.0.0"),
                        author = o.optString("author"),
                        homepage = o.optString("homepage"),
                        sourceURL = o.optString("sourceURL").takeIf { it.isNotBlank() && it != "null" },
                        script = script,
                        enabled = o.optBoolean("enabled", true),
                        sources = platforms,
                        addedAt = o.optLong("addedAtMs", System.currentTimeMillis()),
                    )
                }
            }
            val preferLx = if (mObj.has("preferLXSource")) mObj.optBoolean("preferLXSource") else null
            if (lxList.isNotEmpty() || preferLx != null) {
                app.lxMusicStore.mergeFromSync(lxList, preferLx)
            }

            val mfPlugins = ArrayList<MusicFreePluginConfig>()
            mObj.optJSONArray("musicFreePlugins")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val script = o.optString("script")
                    if (script.isBlank()) continue
                    val caps = o.optJSONArray("capabilities")?.let { a -> (0 until a.length()).mapNotNull { a.optString(it).takeIf(String::isNotBlank) } } ?: emptyList()
                    val sTypes = o.optJSONArray("supportedSearchType")?.let { a -> (0 until a.length()).mapNotNull { a.optString(it).takeIf(String::isNotBlank) } } ?: listOf("music")
                    mfPlugins += MusicFreePluginConfig(
                        id = o.optString("id").ifBlank { java.util.UUID.randomUUID().toString() },
                        name = o.optString("name", "MusicFree 插件"),
                        version = o.optString("version", "1.0.0"),
                        author = o.optString("author"),
                        srcUrl = o.optString("srcUrl").takeIf { it.isNotBlank() && it != "null" },
                        sourceURL = o.optString("sourceURL").takeIf { it.isNotBlank() && it != "null" },
                        script = script,
                        enabled = o.optBoolean("enabled", true),
                        capabilities = caps,
                        supportedSearchType = sTypes.ifEmpty { listOf("music") },
                        addedAt = o.optLong("addedAtMs", System.currentTimeMillis()),
                    )
                }
            }
            val mfSubs = ArrayList<MusicFreeSubscription>()
            mObj.optJSONArray("musicFreeSubscriptions")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val url = o.optString("url").trim()
                    if (url.isEmpty()) continue
                    mfSubs += MusicFreeSubscription(
                        id = o.optString("id").ifBlank { java.util.UUID.randomUUID().toString() },
                        url = url,
                        name = o.optString("name", "MusicFree 订阅"),
                        updatedAt = o.optLong("updatedAtMs", System.currentTimeMillis()),
                        pluginCount = o.optInt("pluginCount", 0),
                    )
                }
            }
            if (mfPlugins.isNotEmpty() || mfSubs.isNotEmpty()) {
                app.musicFreeStore.mergeFromSync(mfPlugins, mfSubs)
            }
        }

        // Hongguo web account login state + cookies
        portable.optJSONObject("hongguoAccount")?.let { hgObj ->
            app.hgWebAccount.applyPortableAuthJson(hgObj)
        }

        // Generic plugin account profiles
        portable.optJSONObject("pluginAccounts")?.let { acctObj ->
            app.pluginAccounts.mergePortableProfiles(acctObj)
        }

        // Home ordering, folded sources & feature tab switches
        portable.optJSONObject("homePrefs")?.let { hp ->
            val st = app.settings
            // 排序、隐藏、文件夹、别名、置顶直接赋值：WebDAV 同步时这里已是三方合并结果，本机改动不会被覆盖
            hp.optJSONArray("homeOrder")?.let { arr ->
                val incOrder = (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank) }
                st.resetHomeOrder()
                if (incOrder.isNotEmpty()) st.updateHomeOrder(incOrder.distinct())
            }
            hp.optJSONArray("homeHidden")?.let { arr ->
                val incHidden = (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank)?.let(SettingsStore::normalizeHomeKey) }
                st.clearHomeHidden()
                st.setHomeHiddenBatch(incHidden, true)
            }
            hp.optJSONArray("homeFolders")?.let { arr ->
                val incFolders = buildList {
                    for (i in 0 until arr.length()) {
                        val o = arr.optJSONObject(i) ?: continue
                        val id = o.optString("id").trim()
                        val name = o.optString("name").trim()
                        val keys = o.optJSONArray("sourceKeys")?.let { ka ->
                            (0 until ka.length()).mapNotNull { ka.optString(it).takeIf(String::isNotBlank)?.let(SettingsStore::normalizeHomeKey) }
                        }.orEmpty()
                        if (id.isNotEmpty() && name.isNotEmpty() && keys.isNotEmpty()) {
                            add(HomeFolder(
                                id = id,
                                name = name,
                                icon = o.optString("icon", "folder").ifBlank { "folder" },
                                sourceKeys = keys,
                                lastActiveKey = o.optString("lastActiveKey").takeIf(String::isNotBlank)?.let(SettingsStore::normalizeHomeKey),
                                locked = o.optBoolean("locked", false),
                            ))
                        }
                    }
                }
                st.replaceFoldersFromSync(incFolders)
            }
            hp.optJSONObject("homeAliases")?.let { obj ->
                val map = LinkedHashMap<String, String>()
                val iter = obj.keys()
                while (iter.hasNext()) {
                    val k = iter.next()
                    val v = obj.optString(k).trim()
                    if (k.isNotBlank() && v.isNotBlank()) map[k] = v
                }
                val keep = map.keys.map(SettingsStore::normalizeHomeKey).toSet()
                st.homeAliases.keys.filterNot { it in keep }.forEach { st.setSourceAlias(it, null) }
                st.setHomeAliasesBulk(map)
            }
            hp.optJSONArray("pinnedSearchSources")?.let { arr ->
                val list = (0 until arr.length()).mapNotNull { arr.optString(it).takeIf(String::isNotBlank) }
                st.setPinnedSearchSourcesBulk(list)
            }
            if (hp.has("showChannelsTab")) st.updateShowChannelsTab(hp.optBoolean("showChannelsTab", true))
            if (hp.has("showMangaTab")) st.updateShowMangaTab(hp.optBoolean("showMangaTab", true))
            if (hp.has("showNovelTab")) st.updateShowNovelTab(hp.optBoolean("showNovelTab", true))
            if (hp.has("showMusicTab")) st.updateShowMusicTab(hp.optBoolean("showMusicTab", true))
            if (hp.has("showTVBoxTab")) st.updateShowTVBoxTab(hp.optBoolean("showTVBoxTab", false))
            if (hp.has("enableCMS")) st.updateEnableCMS(hp.optBoolean("enableCMS", false))
        }

        // Content filter word lists (LWW)
        portable.optJSONObject("contentFilter")?.let { cfObj ->
            val ts = cfObj.optLong("updatedAtMs", 0L)
            if (ts > 0L) {
                fun arrToList(k: String): List<String> {
                    val a = cfObj.optJSONArray(k) ?: return emptyList()
                    return (0 until a.length()).mapNotNull { a.optString(it).takeIf { s -> s.isNotBlank() } }
                }
                app.contentFilter.mergeFromSync(arrToList("cjk"), arrToList("latin"), arrToList("nonConsent"), ts)
            }
        }

        if (portable.has("adultUnlocked")) app.cms.adultUnlocked = portable.optBoolean("adultUnlocked", false)
        if (portable.has("adStripEnabled")) {
            val ad = portable.optBoolean("adStripEnabled", true)
            app.settings.adStripEnabled = ad
            HLSAdFilter.enabled = ad
        }
        return pulled
    }

    private fun mergePortableNovels(
        ctx: Context,
        incBooks: JSONArray?,
        incProg: JSONArray?,
        incMeta: JSONObject?,
    ) {
        val novelSp = ctx.getSharedPreferences("novel", Context.MODE_PRIVATE)
        val cache = NovelCache(File(ctx.filesDir, "novel-cache-v2"))
        val deletedBooks = NovelProgressStore.readDeletedBooks(novelSp)
        incMeta?.optJSONObject("deletedBooks")?.let { delObj ->
            delObj.keys().forEach { k ->
                val ts = delObj.optLong(k, 0L)
                if (ts > (deletedBooks[k] ?: 0L)) deletedBooks[k] = ts
            }
        }

        val progMap = NovelProgressStore.readAll(novelSp)
        val ed = novelSp.edit()

        // 1. Merge incoming progress (keyed by canonical key -> Android progress key `source|bookUrl`)
        val incProgByCanonical = LinkedHashMap<String, Triple<Int, Int, Long>>()
        if (incProg != null) {
            for (i in 0 until incProg.length()) {
                val o = incProg.optJSONObject(i) ?: continue
                val cKey = o.optString("key").trim()
                if (cKey.isEmpty()) continue
                val ch = o.optInt("chapter", 0).coerceAtLeast(0)
                val off = o.optInt("offset", 0).coerceAtLeast(0)
                val ts = o.optLong("updatedAtMs", 0L)
                val chTitle = o.optString("chapterTitle")
                val readTimeSec = o.optDouble("readTimeSec", 0.0)
                val delTs = deletedBooks[cKey] ?: 0L
                if (delTs > 0L && ts <= delTs) continue
                if (delTs > 0L && ts > delTs) deletedBooks.remove(cKey)
                incProgByCanonical[cKey] = Triple(ch, off, ts)

                val pKey = if (cKey.startsWith("web|")) cKey.removePrefix("web|") else {
                    val parts = cKey.split("|")
                    if (parts.size >= 2) "local|${parts[1]}" else cKey
                }
                val cur = progMap[pKey]
                if (cur == null || ts >= cur.updatedAt) {
                    progMap[pKey] = NovelProgressStore.Record(ch, off, ts, chTitle)
                    ed.putInt("reader.offset.$pKey.$ch", off)
                }
                if (readTimeSec > 0.0) {
                    val incMs = (readTimeSec * 1000.0).toLong()
                    val curMs = novelSp.getLong("reader.time.$pKey", 0L)
                    if (incMs > curMs) ed.putLong("reader.time.$pKey", incMs)
                }
            }
        }

        // 2. Merge incoming web books into NovelCache (respecting deletion tombstones)
        val existingByKey = cache.books().associateBy { "web|${it.source}|${it.book.url}" }
        if (incBooks != null) {
            for (i in 0 until incBooks.length()) {
                val o = incBooks.optJSONObject(i) ?: continue
                val src = o.optString("sourceURL").trim()
                val bookUrl = o.optString("bookURL").trim()
                val title = o.optString("title").trim()
                if (src.isEmpty() || bookUrl.isEmpty() || title.isEmpty()) continue
                val cKey = "web|$src|$bookUrl"
                val addedMs = o.optLong("addedAtMs", 0L)
                val progTs = incProgByCanonical[cKey]?.third ?: (progMap["$src|$bookUrl"]?.updatedAt ?: 0L)
                val latestMs = maxOf(addedMs, progTs)
                val delTs = deletedBooks[cKey] ?: 0L
                if (delTs > 0L && latestMs <= delTs) continue
                if (delTs > 0L && latestMs > delTs) deletedBooks.remove(cKey)

                val chArr = o.optJSONArray("chapters")
                val chapters = ArrayList<NovelChapter>()
                if (chArr != null) {
                    for (j in 0 until chArr.length()) {
                        val co = chArr.optJSONObject(j) ?: continue
                        chapters += NovelChapter(co.optString("title"), co.optString("url"), j)
                    }
                }
                val existing = existingByKey[cKey]
                if (existing == null || chapters.size > existing.chapters.size) {
                    val hit = NovelHit(
                        name = title,
                        author = o.optString("author").takeUnless { it == "null" }.orEmpty(),
                        url = bookUrl,
                        cover = o.optString("coverURL").takeUnless { it == "null" }.orEmpty(),
                    )
                    cache.saveBook(src, hit, chapters.ifEmpty { existing?.chapters.orEmpty() }, existing?.details, addedAtMs = addedMs)
                }
            }
        }

        // 3. Enforce deletion tombstones on existing cached books
        for (saved in cache.books()) {
            val cKey = "web|${saved.source}|${saved.book.url}"
            val pKey = "${saved.source}|${saved.book.url}"
            val delTs = deletedBooks[cKey] ?: 0L
            if (delTs > 0L) {
                val latestMs = maxOf(saved.addedAt, progMap[pKey]?.updatedAt ?: 0L)
                if (latestMs <= delTs) {
                    cache.removeBook(saved.source, saved.book.url)
                    progMap.remove(pKey)
                }
            }
        }

        // 4. Keep `"last"` synchronized with the newest read book across all books
        val newestEntry = progMap.entries.maxByOrNull { it.value.updatedAt }
        if (newestEntry != null) {
            val k = newestEntry.key
            val rec = newestEntry.value
            val sep = k.indexOf('|')
            if (sep > 0) {
                val src = k.substring(0, sep)
                val url = k.substring(sep + 1)
                val matched = cache.books().firstOrNull { it.source == src && it.book.url == url }
                val lastJson = JSONObject()
                    .put("source", src)
                    .put("name", matched?.book?.name ?: "")
                    .put("author", matched?.book?.author ?: "")
                    .put("url", url)
                    .put("chapter", rec.chapter)
                ed.putString("last", lastJson.toString())
            }
        }
        ed.commit()
        NovelProgressStore.writeAll(novelSp, progMap)
        NovelProgressStore.writeDeletedBooks(novelSp, deletedBooks)
    }

    // ── SharedPreferences Export / Smart Merge ──────────────────────────────────────────────────────────

    internal val BACKUP_PREFS = listOf("idj", "library", "novel", "danmaku", "player", "stv_music_fx_v1", "idj_player_prefs")

    private fun shouldBackupPrefKey(prefName: String, key: String): Boolean {
        // WebDAV credentials never leave device; Hongguo auth syncs cleanly via `portable.hongguoAccount`.
        if (key.startsWith("stv.hg.web.") || key.startsWith("hg.web.") || key.startsWith("stv.webdav.") || key.startsWith("webdav.")) return false
        // 设备 ID、引导页、更新检查、缓存等只属于本机，不导出也不导入
        if (SyncPrefKeys.isDeviceLocal(prefName, key)) return false
        // Legado sources are exported separately in `legadoSourcesBase64` to avoid duplicating multi-MB blobs.
        if (prefName == "novel" && key == "sources") return false
        return true
    }

    private fun exportAndroidPrefs(ctx: Context): JSONObject {
        val out = JSONObject()
        for (name in BACKUP_PREFS) {
            val sp = ctx.getSharedPreferences(name, Context.MODE_PRIVATE)
            val entries = JSONObject()
            val all = sp.all
            for (k in all.keys.sorted()) {
                val v = all[k]
                if (!shouldBackupPrefKey(name, k) || v == null) continue
                val entry = JSONObject()
                when (v) {
                    is Boolean -> entry.put("t", "b").put("v", v)
                    is Int -> entry.put("t", "i").put("v", v)
                    is Long -> entry.put("t", "l").put("v", v)
                    is Float -> entry.put("t", "f").put("v", v.toDouble())
                    is String -> entry.put("t", "s").put("v", v)
                    is Set<*> -> entry.put("t", "ss").put("v", JSONArray(v.filterIsInstance<String>().sorted()))
                    else -> continue
                }
                entries.put(k, entry)
            }
            if (entries.length() > 0) out.put(name, entries)
        }
        return out
    }

    private fun mergeAndroidPrefs(ctx: Context, allPrefs: JSONObject) {
        for (name in BACKUP_PREFS) {
            val incoming = allPrefs.optJSONObject(name) ?: continue
            val sp = ctx.getSharedPreferences(name, Context.MODE_PRIVATE)
            val ed = sp.edit()
            val keys = incoming.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                if (!shouldBackupPrefKey(name, k)) continue
                val entry = incoming.optJSONObject(k) ?: continue
                val type = entry.optString("t")
                when {
                    name == "library" && (k == "history" || k == "historyMeta" || k == "fav" || k == "favMeta" || k == "search" || k == "searchMeta") -> {
                        // Handled atomically after the key loop so collections and their LWW tombstones always merge together.
                    }
                    name == "idj" && (k == "stv.manga.favorites" || k == "stv.manga.favMeta" || k == "stv.manga.progress" || k == "stv.manga.progressMeta" ||
                        k == MusicStore.FAVORITES_KEY || k == MusicStore.RECENTS_KEY || k == MusicStore.PLAYLISTS_KEY ||
                        k == MusicStore.NAS_KEY || k == MusicStore.SOURCES_KEY || k == MusicStore.SYNC_META_KEY ||
                        k == "stv.contentFilter.cjk" || k == "stv.contentFilter.latin" || k == "stv.contentFilter.nonConsent" || k == "stv.contentFilter.updatedAt") -> {
                        // Handled atomically after the key loop.
                    }
                    name == "novel" && (k == NovelProgressStore.KEY_BOOK_PROGRESS || k == NovelProgressStore.KEY_SHELF_META || k == "last") -> {
                        // Handled atomically after the key loop.
                    }
                    name == "novel" && k.startsWith("reader.time.") && type == "l" -> {
                        val cur = sp.getLong(k, 0L)
                        val inc = entry.optLong("v", 0L)
                        if (inc > cur) ed.putLong(k, inc)
                    }
                    name == "idj" && k == PluginStore.KEY && type == "s" -> {
                        val merged = mergeJsonArrayByKey(entry.optString("v", "[]"), sp.getString(k, "[]") ?: "[]", "id")
                        ed.putString(k, merged)
                    }
                    name == "idj" && k == PluginStore.SUBS && type == "s" -> {
                        val merged = mergeJsonArrayByKey(entry.optString("v", "[]"), sp.getString(k, "[]") ?: "[]", "url")
                        ed.putString(k, merged)
                    }
                    name == "idj" && k == CMSStore.KEY && type == "s" -> {
                        val merged = mergeJsonArrayByKey(entry.optString("v", "[]"), sp.getString(k, "[]") ?: "[]", "key")
                        ed.putString(k, merged)
                    }
                    name == "idj" && k == "stv.tg.channels" && type == "s" -> {
                        val merged = mergeJsonArrayByKey(entry.optString("v", "[]"), sp.getString(k, "[]") ?: "[]", "username")
                        ed.putString(k, merged)
                    }
                    name == "idj" && k == "stv.tg.rules" && type == "s" -> {
                        val merged = mergeJsonArrayByKey(entry.optString("v", "[]"), sp.getString(k, "[]") ?: "[]", "id")
                        ed.putString(k, merged)
                    }
                    else -> when (type) {
                        "b" -> ed.putBoolean(k, entry.optBoolean("v"))
                        "i" -> ed.putInt(k, entry.optInt("v"))
                        "l" -> ed.putLong(k, entry.optLong("v"))
                        "f" -> ed.putFloat(k, entry.optDouble("v").toFloat())
                        "s" -> ed.putString(k, entry.optString("v"))
                        "ss" -> {
                            val a = entry.optJSONArray("v")
                            if (a != null) {
                                val s = LinkedHashSet<String>()
                                for (i in 0 until a.length()) s += a.optString(i)
                                ed.putStringSet(k, s)
                            }
                        }
                    }
                }
            }
            if (name == "library") {
                if (incoming.has("history") || incoming.has("historyMeta")) {
                    val localList = parseHistoryJson(sp.getString("history", "[]") ?: "[]")
                    val localMeta = WatchHistoryMeta.fromJSON(sp.getString("historyMeta", null))
                    val incList = parseHistoryJson(incoming.optJSONObject("history")?.optString("v", "[]") ?: "[]")
                    val incMeta = WatchHistoryMeta.fromJSON(incoming.optJSONObject("historyMeta")?.optString("v", null))
                    val (merged, mergedMeta) = LibraryStore.mergeWatchHistoryState(localList, localMeta, incList, incMeta)
                    val outArr = JSONArray()
                    merged.forEach {
                        outArr.put(JSONObject().put("sid", it.seriesId).put("title", it.title).put("cover", it.cover).put("idx", it.episodeIndex)
                            .put("ep", it.episodeNumber).put("sec", it.seconds).put("dur", it.duration).put("at", it.updatedAt).put("epTitle", it.episodeTitle).put("epGroup", it.episodeGroup))
                    }
                    ed.putString("history", outArr.toString())
                    ed.putString("historyMeta", mergedMeta.toJSON().toString())
                }
                if (incoming.has("fav") || incoming.has("favMeta")) {
                    val localMap = parseFavJson(sp.getString("fav", "{}") ?: "{}")
                    val localMeta = FavoritesMeta.fromJSON(sp.getString("favMeta", null))
                    val incMap = parseFavJson(incoming.optJSONObject("fav")?.optString("v", "{}") ?: "{}")
                    val incMeta = FavoritesMeta.fromJSON(incoming.optJSONObject("favMeta")?.optString("v", null))
                    val (merged, mergedMeta) = LibraryStore.mergeFavoritesState(localMap, localMeta, incMap, incMeta)
                    val outObj = JSONObject()
                    merged.forEach { (k, v) -> outObj.put(k, JSONObject().put("title", v.first).put("cover", v.second).put("at", v.third)) }
                    ed.putString("fav", outObj.toString())
                    ed.putString("favMeta", mergedMeta.toJSON().toString())
                }
                if (incoming.has("search") || incoming.has("searchMeta")) {
                    val localItems = parseStringArrayJson(sp.getString("search", "[]") ?: "[]")
                    val localMeta = SearchHistoryMeta.fromJSON(sp.getString("searchMeta", null))
                    val incItems = parseStringArrayJson(incoming.optJSONObject("search")?.optString("v", "[]") ?: "[]")
                    val incMeta = SearchHistoryMeta.fromJSON(incoming.optJSONObject("searchMeta")?.optString("v", null))
                    val (mergedItems, mergedMeta) = LibraryStore.mergeSearchHistoryState(
                        localItems = localItems,
                        localMeta = localMeta,
                        incomingItems = incItems,
                        incomingMeta = incMeta,
                        limit = LibraryStore.SEARCH_HISTORY_LIMIT,
                    )
                    ed.putString("search", JSONArray(mergedItems).toString())
                    ed.putString("searchMeta", mergedMeta.toJSON().toString())
                }
            }
            if (name == "idj") {
                if (incoming.has("stv.manga.favorites") || incoming.has("stv.manga.favMeta")) {
                    val localFavs = parseMangaItemsJson(sp.getString("stv.manga.favorites", "[]") ?: "[]")
                    val localMeta = MangaStore.FavMeta.fromJSON(sp.getString("stv.manga.favMeta", null))
                    val incFavs = parseMangaItemsJson(incoming.optJSONObject("stv.manga.favorites")?.optString("v", "[]") ?: "[]")
                    val incMeta = MangaStore.FavMeta.fromJSON(incoming.optJSONObject("stv.manga.favMeta")?.optString("v", null))
                    val (merged, mergedMeta) = MangaStore.mergeFavoritesState(localFavs, localMeta, incFavs, incMeta)
                    ed.putString("stv.manga.favorites", JSONArray(merged.map { it.json() }).toString())
                    ed.putString("stv.manga.favMeta", mergedMeta.toJSON().toString())
                }
                if (incoming.has("stv.manga.progress") || incoming.has("stv.manga.progressMeta")) {
                    val localProg = parseMangaProgressJson(sp.getString("stv.manga.progress", "[]") ?: "[]")
                    val localPMeta = MangaStore.ProgressMeta.fromJSON(sp.getString("stv.manga.progressMeta", null))
                    val incProg = parseMangaProgressJson(incoming.optJSONObject("stv.manga.progress")?.optString("v", "[]") ?: "[]")
                    val incPMeta = MangaStore.ProgressMeta.fromJSON(incoming.optJSONObject("stv.manga.progressMeta")?.optString("v", null))
                    val (merged, mergedMeta) = MangaStore.mergeProgressState(localProg, localPMeta, incProg, incPMeta)
                    ed.putString("stv.manga.progress", JSONArray(merged.map { p ->
                        JSONObject().put("item", p.item.json()).put("chapterId", p.chapterId).put("chapterTitle", p.chapterTitle)
                            .put("page", p.page).put("pages", p.pages).put("at", p.at)
                    }).toString())
                    ed.putString("stv.manga.progressMeta", mergedMeta.toJSON().toString())
                }
                if (incoming.has(MusicStore.FAVORITES_KEY) || incoming.has(MusicStore.RECENTS_KEY) ||
                    incoming.has(MusicStore.PLAYLISTS_KEY) || incoming.has(MusicStore.NAS_KEY) ||
                    incoming.has(MusicStore.SOURCES_KEY) || incoming.has(MusicStore.SYNC_META_KEY)
                ) {
                    val trackListType = object : TypeToken<List<MusicTrack>>() {}.type
                    val plListType = object : TypeToken<List<MusicPlaylist>>() {}.type
                    val nasListType = object : TypeToken<List<MusicNASConfig>>() {}.type
                    val srcListType = object : TypeToken<List<MusicSourcePref>>() {}.type
                    fun <T> parseLocal(key: String, type: java.lang.reflect.Type): List<T> =
                        runCatching { sp.getString(key, null)?.let { gson.fromJson<List<T>>(it, type) } }.getOrNull() ?: emptyList()
                    fun <T> parseInc(key: String, type: java.lang.reflect.Type): List<T> =
                        runCatching { incoming.optJSONObject(key)?.optString("v", null)?.let { gson.fromJson<List<T>>(it, type) } }.getOrNull() ?: emptyList()
                    val localMeta = runCatching { sp.getString(MusicStore.SYNC_META_KEY, null)?.let { gson.fromJson(it, MusicSyncMeta::class.java) } }.getOrNull() ?: MusicSyncMeta()
                    val incMeta = runCatching { incoming.optJSONObject(MusicStore.SYNC_META_KEY)?.optString("v", null)?.let { gson.fromJson(it, MusicSyncMeta::class.java) } }.getOrNull() ?: MusicSyncMeta()
                    val merged = MusicStore.mergeState(
                        localFavs = parseLocal(MusicStore.FAVORITES_KEY, trackListType),
                        localRecents = parseLocal(MusicStore.RECENTS_KEY, trackListType),
                        localPlaylists = parseLocal(MusicStore.PLAYLISTS_KEY, plListType),
                        localNas = parseLocal(MusicStore.NAS_KEY, nasListType),
                        localSources = parseLocal(MusicStore.SOURCES_KEY, srcListType),
                        localMeta = localMeta,
                        incomingFavs = parseInc(MusicStore.FAVORITES_KEY, trackListType),
                        incomingRecents = parseInc(MusicStore.RECENTS_KEY, trackListType),
                        incomingPlaylists = parseInc(MusicStore.PLAYLISTS_KEY, plListType),
                        incomingNas = parseInc(MusicStore.NAS_KEY, nasListType),
                        incomingSources = parseInc(MusicStore.SOURCES_KEY, srcListType),
                        incomingMeta = incMeta,
                    )
                    ed.putString(MusicStore.FAVORITES_KEY, gson.toJson(merged.favorites))
                    ed.putString(MusicStore.RECENTS_KEY, gson.toJson(merged.recents))
                    ed.putString(MusicStore.PLAYLISTS_KEY, gson.toJson(merged.playlists))
                    ed.putString(MusicStore.NAS_KEY, gson.toJson(merged.nas))
                    ed.putString(MusicStore.SOURCES_KEY, gson.toJson(merged.sources))
                    ed.putString(MusicStore.SYNC_META_KEY, gson.toJson(merged.meta))
                }
                if (incoming.has("stv.contentFilter.cjk") || incoming.has("stv.contentFilter.latin") || incoming.has("stv.contentFilter.nonConsent")) {
                    val curTs = sp.getLong("stv.contentFilter.updatedAt", 0L)
                    val incTs = incoming.optJSONObject("stv.contentFilter.updatedAt")?.optLong("v", 0L) ?: 0L
                    if (incTs >= curTs) {
                        for (ck in listOf("stv.contentFilter.cjk", "stv.contentFilter.latin", "stv.contentFilter.nonConsent")) {
                            incoming.optJSONObject(ck)?.optString("v")?.let { ed.putString(ck, it) }
                        }
                        if (incTs > 0L) ed.putLong("stv.contentFilter.updatedAt", incTs)
                    }
                }
            }
            if (name == "novel") {
                if (incoming.has(NovelProgressStore.KEY_BOOK_PROGRESS) || incoming.has(NovelProgressStore.KEY_SHELF_META) || incoming.has("last")) {
                    val localProg = NovelProgressStore.readAll(sp)
                    val localDel = NovelProgressStore.readDeletedBooks(sp)
                    runCatching {
                        val incDelObj = JSONObject(incoming.optJSONObject(NovelProgressStore.KEY_SHELF_META)?.optString("v", "{}") ?: "{}").optJSONObject("deletedBooks")
                        incDelObj?.keys()?.forEach { k ->
                            val ts = incDelObj.optLong(k, 0L)
                            if (ts > (localDel[k] ?: 0L)) localDel[k] = ts
                        }
                    }
                    runCatching {
                        val incProgObj = JSONObject(incoming.optJSONObject(NovelProgressStore.KEY_BOOK_PROGRESS)?.optString("v", "{}") ?: "{}")
                        incProgObj.keys().forEach { k ->
                            val v = incProgObj.optJSONObject(k) ?: return@forEach
                            val rec = NovelProgressStore.Record(v.optInt("chapter", 0), v.optInt("offset", 0), v.optLong("updatedAt", 0L), v.optString("chapterTitle"))
                            val cur = localProg[k]
                            if (cur == null || rec.updatedAt >= cur.updatedAt) localProg[k] = rec
                        }
                    }
                    val outProg = JSONObject()
                    localProg.forEach { (k, r) ->
                        val cKey = if (k.startsWith("local|")) k else "web|$k"
                        val delTs = localDel[cKey] ?: 0L
                        if (delTs <= 0L || r.updatedAt > delTs) {
                            outProg.put(k, JSONObject().put("chapter", r.chapter).put("offset", r.offset).put("updatedAt", r.updatedAt).put("chapterTitle", r.chapterTitle))
                        }
                    }
                    val delJson = JSONObject()
                    localDel.forEach { (k, v) -> delJson.put(k, v) }
                    ed.putString(NovelProgressStore.KEY_BOOK_PROGRESS, outProg.toString())
                    ed.putString(NovelProgressStore.KEY_SHELF_META, JSONObject().put("deletedBooks", delJson).toString())
                    if (localProg.isEmpty()) {
                        incoming.optJSONObject("last")?.optString("v")?.takeIf { it.isNotBlank() }?.let { ed.putString("last", it) }
                    }
                }
            }
            ed.commit()
        }
    }

    private fun parseHistoryJson(raw: String): List<WatchProgress> {
        val out = ArrayList<WatchProgress>()
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val sid = LibraryStore.normalizePortableSid(o.optString("sid"))
                if (sid.isEmpty()) continue
                out += WatchProgress(
                    seriesId = sid,
                    title = o.optString("title"),
                    cover = o.optString("cover"),
                    episodeIndex = o.optInt("idx", 0),
                    episodeNumber = o.optInt("ep", 1),
                    seconds = o.optDouble("sec", 0.0),
                    duration = o.optDouble("dur", 0.0),
                    updatedAt = o.optLong("at", 0L),
                    episodeTitle = o.optString("epTitle"),
                    episodeGroup = o.optString("epGroup"),
                )
            }
        }
        return out
    }

    private fun parseFavJson(raw: String): Map<String, Triple<String, String, Long>> {
        val out = LinkedHashMap<String, Triple<String, String, Long>>()
        runCatching {
            val obj = JSONObject(raw)
            obj.keys().forEach { rawK ->
                val v = obj.optJSONObject(rawK) ?: return@forEach
                val k = LibraryStore.normalizePortableSid(rawK)
                out[k] = Triple(v.optString("title"), v.optString("cover"), v.optLong("at", 0L))
            }
        }
        return out
    }

    private fun parseMangaItemsJson(raw: String): List<MangaItem> {
        val out = ArrayList<MangaItem>()
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) arr.optJSONObject(i)?.let { out += MangaItem.from(it) }
        }
        return out
    }

    private fun parseMangaProgressJson(raw: String): List<MangaStore.Progress> {
        val out = ArrayList<MangaStore.Progress>()
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val itemObj = o.optJSONObject("item") ?: continue
                val item = MangaItem.from(itemObj)
                out += MangaStore.Progress(item, o.optString("chapterId"), o.optString("chapterTitle"), o.optInt("page"), o.optInt("pages"), o.optLong("at", 0L))
            }
        }
        return out
    }

    private fun parseStringArrayJson(raw: String): List<String> {
        val out = ArrayList<String>()
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) arr.optString(i).takeIf { it.isNotBlank() }?.let { out += it }
        }
        return out
    }

    private fun mergeHistoryJson(curRaw: String, incRaw: String): String {
        val bySid = LinkedHashMap<String, JSONObject>()
        fun read(raw: String) {
            runCatching {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val sid = o.optString("sid")
                    if (sid.isEmpty()) continue
                    val prev = bySid[sid]
                    if (prev == null || o.optLong("at") >= prev.optLong("at")) bySid[sid] = o
                }
            }
        }
        read(curRaw); read(incRaw)
        val sorted = bySid.values.sortedByDescending { it.optLong("at") }.take(200)
        return JSONArray(sorted).toString()
    }

    private fun mergeFavJson(curRaw: String, incRaw: String): String {
        val out = runCatching { JSONObject(curRaw) }.getOrDefault(JSONObject())
        runCatching {
            val inc = JSONObject(incRaw)
            val keys = inc.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val v = inc.optJSONObject(k) ?: continue
                val prev = out.optJSONObject(k)
                if (prev == null || v.optLong("at") >= prev.optLong("at")) out.put(k, v)
            }
        }
        return out.toString()
    }

    private fun mergeStringArrayJson(primary: String, secondary: String, limit: Int): String {
        val seen = LinkedHashSet<String>()
        for (raw in listOf(primary, secondary)) {
            runCatching {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val s = arr.optString(i)
                    if (s.isNotBlank() && seen.size < limit) seen += s
                }
            }
        }
        return JSONArray(seen.toList()).toString()
    }

    private fun mergeJsonArrayByKey(primary: String, secondary: String, idKey: String): String {
        val seen = HashSet<String>()
        val out = JSONArray()
        for (raw in listOf(primary, secondary)) {
            runCatching {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString(idKey)
                    if (id.isNotEmpty() && seen.add(id)) out.put(o)
                }
            }
        }
        return out.toString()
    }

    private fun mergeLegadoSources(ctx: Context, incRaw: String) {
        val sp = ctx.getSharedPreferences("novel", Context.MODE_PRIVATE)
        val curRaw = sp.getString("sources", "[]") ?: "[]"
        val seen = HashSet<String>()
        val out = JSONArray()
        fun addAll(raw: String) {
            runCatching {
                val trimmed = raw.trim().removePrefix("\uFEFF")
                val arr = if (trimmed.startsWith("[")) JSONArray(trimmed) else JSONArray().put(JSONObject(trimmed))
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("bookSourceUrl").ifEmpty { o.optString("sourceUrl") }
                    if (id.isNotBlank() && seen.add(id)) out.put(o)
                }
            }
        }
        addAll(incRaw)
        addAll(curRaw)
        if (out.length() > 0) sp.edit().putString("sources", out.toString()).commit()
    }

    // ── Compression & Wire Framing (100% compatible with Apple NSData .zlib = raw deflate) ─────────────

    internal fun encodeArchive(jsonBytes: ByteArray): ByteArray {
        val deflater = Deflater(Deflater.DEFAULT_COMPRESSION, true) // nowrap = true -> RFC 1951 raw deflate (matches iOS)
        return try {
            deflater.setInput(jsonBytes)
            deflater.finish()
            val out = ByteArrayOutputStream(jsonBytes.size / 2 + 16)
            out.write(BINARY_HEADER)
            val buf = ByteArray(8192)
            while (!deflater.finished()) {
                val n = deflater.deflate(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
            out.toByteArray()
        } catch (_: Exception) {
            jsonBytes
        } finally {
            deflater.end()
        }
    }

    internal fun decodeArchive(raw: ByteArray): ByteArray {
        if (raw.size >= BINARY_HEADER.size && BINARY_HEADER.indices.all { raw[it] == BINARY_HEADER[it] }) {
            val payload = raw.copyOfRange(BINARY_HEADER.size, raw.size)
            // First try raw deflate (nowrap = true, iOS NSData .zlib), then fallback to standard zlib header.
            return inflate(payload, nowrap = true) ?: inflate(payload, nowrap = false)
                ?: throw BackupException("备份文件已损坏或版本不受支持")
        }
        return raw
    }

    private fun inflate(payload: ByteArray, nowrap: Boolean): ByteArray? {
        val inflater = Inflater(nowrap)
        return try {
            inflater.setInput(payload)
            val out = ByteArrayOutputStream(payload.size * 2)
            val buf = ByteArray(8192)
            while (!inflater.finished()) {
                val n = inflater.inflate(buf)
                if (n <= 0) {
                    if (inflater.needsInput() || inflater.needsDictionary()) break
                } else {
                    out.write(buf, 0, n)
                }
                if (out.size() > (96 shl 20)) return null
            }
            val bytes = out.toByteArray()
            bytes.takeIf { it.isNotEmpty() && it[0] == '{'.code.toByte() }
        } catch (_: Exception) {
            null
        } finally {
            inflater.end()
        }
    }

    private fun b64(bytes: ByteArray): String = Base64.encodeToString(bytes, Base64.NO_WRAP)
    private fun unb64(s: String): ByteArray = Base64.decode(s, Base64.DEFAULT)

    private fun writeAtomic(dest: File, bytes: ByteArray) {
        dest.parentFile?.mkdirs()
        val tmp = File(dest.path + ".tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(dest)) { dest.delete(); tmp.renameTo(dest) }
    }

    private fun isSafeSingleName(name: String): Boolean =
        name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\') && !name.contains('\u0000')

    private fun isSafeRelativePath(rel: String): Boolean {
        val parts = rel.split('/')
        return parts.isNotEmpty() && parts.all { isSafeSingleName(it) }
    }
}
