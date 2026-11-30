package app.iduanju.plugin

import android.content.Context
import android.webkit.CookieManager
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateSetOf
import app.iduanju.IdjApp
import app.iduanju.core.plugin.PluginException
import app.iduanju.core.plugin.PluginOut
import app.iduanju.core.plugin.PluginVideo
import app.iduanju.core.util.ContentFilter
import app.iduanju.data.WatchProgress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

data class PluginAccountProfile(
    val id: String = "",
    val nickname: String,
    val avatarUrl: String = "",
    val subtitle: String = "",
)

data class PluginQrSession(
    val pluginId: String,
    val token: String,
    val qrImageBase64: String?,
    val qrUrl: String?,
    val expiresIn: Int,
    val extra: JSONObject,
)

sealed class PluginQrStatus {
    data object Waiting : PluginQrStatus()
    data object Scanned : PluginQrStatus()
    data object Confirmed : PluginQrStatus()
    data object Expired : PluginQrStatus()
    data class Failed(val message: String) : PluginQrStatus()
}

/**
 * Generic account / login / cloud-sync manager for ANY installed idj1 plugin declaring `permissions.login: true`.
 * Zero site-specific logic.
 */
class PluginAccountManager(ctx: Context) {
    private val sp = ctx.getSharedPreferences("idj", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val profiles = mutableStateMapOf<String, PluginAccountProfile>()
    val lastSyncNote = mutableStateMapOf<String, String>()
    val syncing = mutableStateSetOf<String>()

    private val lastReportedAt = HashMap<String, Long>()
    private val lastPullAt = HashMap<String, Long>()

    init {
        loadProfiles()
    }

    fun reloadFromPrefs() {
        profiles.clear()
        loadProfiles()
    }

    fun mergePortableProfiles(obj: JSONObject) {
        var changed = false
        for (k in obj.keys()) {
            val p = obj.optJSONObject(k) ?: continue
            val nick = p.optString("nickname").trim()
            if (nick.isNotEmpty() && profiles[k] == null) {
                profiles[k] = PluginAccountProfile(
                    id = p.optString("id"),
                    nickname = nick,
                    avatarUrl = p.optString("avatarURL").ifEmpty { p.optString("avatarUrl") },
                    subtitle = p.optString("subtitle"),
                )
                changed = true
            }
        }
        if (changed) saveProfiles()
    }

    private fun loadProfiles() {
        val raw = sp.getString(KEY_PROFILES, null) ?: return
        val o = runCatching { JSONObject(raw) }.getOrNull() ?: return
        for (k in o.keys()) {
            val p = o.optJSONObject(k) ?: continue
            val nick = p.optString("nickname").trim()
            if (nick.isNotEmpty()) {
                profiles[k] = PluginAccountProfile(
                    id = p.optString("id"),
                    nickname = nick,
                    avatarUrl = p.optString("avatarUrl"),
                    subtitle = p.optString("subtitle"),
                )
            }
        }
    }

    private fun saveProfiles() {
        val root = JSONObject()
        for ((k, p) in profiles) {
            root.put(k, JSONObject()
                .put("id", p.id)
                .put("nickname", p.nickname)
                .put("avatarUrl", p.avatarUrl)
                .put("subtitle", p.subtitle))
        }
        sp.edit().putString(KEY_PROFILES, root.toString()).apply()
    }

    fun profile(pluginId: String): PluginAccountProfile? = profiles[pluginId]
    fun isLoggedIn(pluginId: String): Boolean = profiles[pluginId] != null

    fun supportsQrLogin(pluginId: String): Boolean {
        val plugins = IdjApp.instance.plugins
        val m = plugins.manifest(pluginId) ?: return false
        if (!m.login) return false
        return plugins.hasCapability(pluginId, "authQrStart") && plugins.hasCapability(pluginId, "authQrPoll")
    }

    fun loginUrl(pluginId: String): String? {
        val m = IdjApp.instance.plugins.manifest(pluginId) ?: return null
        if (!m.login) return null
        m.loginUrl?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        val host = m.httpDomains.firstOrNull { !it.startsWith("*.") } ?: return null
        return "https://$host/"
    }

    fun onPluginRemoved(pluginId: String) {
        profiles.remove(pluginId)
        lastSyncNote.remove(pluginId)
        syncing.remove(pluginId)
        saveProfiles()
    }

    fun onPluginDataCleared(pluginId: String) {
        profiles.remove(pluginId)
        lastSyncNote.remove(pluginId)
        saveProfiles()
    }

    suspend fun startQrLogin(pluginId: String): PluginQrSession = withContext(Dispatchers.IO) {
        val v = IdjApp.instance.plugins.video(pluginId)
        val o = v.callRaw("authQrStart", JSONObject(), 15.0)
        val token = PluginOut.s(o.opt("token"), 500)
        var rawImg = o.optString("qrImage").trim().ifEmpty { null }
        if (rawImg != null) {
            val idx = rawImg.indexOf("base64,")
            if (idx >= 0) rawImg = rawImg.substring(idx + 7)
        }
        val qrUrl = PluginOut.url(o.opt("qrUrl")).ifEmpty { null }
        if (token.isEmpty() && rawImg == null && qrUrl == null) {
            throw PluginException("E_PARSE", "插件未返回有效的登录二维码")
        }
        PluginQrSession(
            pluginId = pluginId,
            token = token,
            qrImageBase64 = rawImg,
            qrUrl = qrUrl,
            expiresIn = maxOf(30, o.optInt("expiresIn", 180)),
            extra = o.optJSONObject("extra") ?: JSONObject(),
        )
    }

    suspend fun pollQrLogin(session: PluginQrSession): PluginQrStatus = withContext(Dispatchers.IO) {
        try {
            val v = IdjApp.instance.plugins.video(session.pluginId)
            val o = v.callRaw(
                "authQrPoll",
                JSONObject().put("token", session.token).put("extra", session.extra),
                15.0,
            )
            val st = PluginOut.s(o.opt("status"), 32).lowercase()
            val msg = PluginOut.s(o.opt("message"), 200)
            when (st) {
                "waiting" -> PluginQrStatus.Waiting
                "scanned" -> PluginQrStatus.Scanned
                "confirmed" -> PluginQrStatus.Confirmed
                "expired" -> PluginQrStatus.Expired
                else -> PluginQrStatus.Failed(msg.ifEmpty { "登录状态异常" })
            }
        } catch (e: Exception) {
            PluginQrStatus.Failed((e as? PluginException)?.friendly ?: (e.message ?: "轮询失败"))
        }
    }

    suspend fun refreshProfile(pluginId: String, pullAfter: Boolean = true): PluginAccountProfile? {
        val ia = IdjApp.instance
        val m = ia.plugins.manifest(pluginId) ?: return null
        if (!m.login) return null
        if (!ia.plugins.hasCapability(pluginId, "accountProfile") && !ia.plugins.hasCapability(pluginId, "account")) {
            return profiles[pluginId]
        }
        withContext(Dispatchers.Main) { syncing.add(pluginId) }
        try {
            val o = withContext(Dispatchers.IO) {
                ia.plugins.video(pluginId).callRaw("accountProfile", JSONObject(), 15.0)
            }
            val loggedIn = o.optBoolean("loggedIn", false)
            val nick = PluginOut.s(o.opt("nickname") ?: o.opt("name"), 80)
            if (loggedIn && nick.isNotEmpty()) {
                val prof = PluginAccountProfile(
                    id = PluginOut.s(o.opt("id"), 120),
                    nickname = nick,
                    avatarUrl = PluginOut.url(o.opt("avatar") ?: o.opt("avatarUrl")),
                    subtitle = PluginOut.s(o.opt("subtitle"), 120),
                )
                withContext(Dispatchers.Main) {
                    profiles[pluginId] = prof
                    saveProfiles()
                }
                if (pullAfter) scope.launch { syncAccount(pluginId, force = false) }
                return prof
            } else if (o.has("loggedIn") && !loggedIn) {
                withContext(Dispatchers.Main) {
                    profiles.remove(pluginId)
                    saveProfiles()
                }
                return null
            }
        } catch (e: Exception) {
            ia.plugins.log(pluginId, "账号状态刷新失败：${e.message}")
        } finally {
            withContext(Dispatchers.Main) { syncing.remove(pluginId) }
        }
        return profiles[pluginId]
    }

    suspend fun syncAccount(pluginId: String, force: Boolean = false) {
        if (!isLoggedIn(pluginId)) return
        val now = System.currentTimeMillis()
        synchronized(lastPullAt) {
            val prev = lastPullAt[pluginId] ?: 0L
            if (!force && now - prev < PULL_THROTTLE_MS) return
            lastPullAt[pluginId] = now
        }
        val ia = IdjApp.instance
        withContext(Dispatchers.Main) { syncing.add(pluginId) }
        var syncedHist = 0
        var syncedFav = 0
        var firstErr: String? = null
        try {
            if (ia.plugins.hasCapability(pluginId, "accountHistory") || ia.plugins.hasCapability(pluginId, "account")) {
                try {
                    val o = withContext(Dispatchers.IO) {
                        ia.plugins.video(pluginId).callRaw("accountHistory", JSONObject().put("page", 1), 20.0)
                    }
                    val list = PluginOut.objs(o.opt("items"), 200).mapNotNull { it ->
                        val rawSid = PluginOut.s(it.opt("seriesId") ?: it.opt("id"), 120)
                        val title = PluginOut.s(it.opt("title"), 200)
                        if (rawSid.isEmpty() || ContentFilter.isBlocked(listOf(title))) return@mapNotNull null
                        val ep = maxOf(1, it.optInt("episodeNumber", 1))
                        val posMs = it.optDouble("positionMs", 0.0).coerceAtLeast(0.0)
                        val durMs = it.optDouble("durationMs", 0.0).coerceAtLeast(0.0)
                        val updRaw = it.optLong("updatedAtMs", 0L)
                        val updatedAt = when {
                            updRaw > 1_000_000_000_000L -> updRaw
                            updRaw > 1_000_000_000L -> updRaw * 1000L
                            else -> System.currentTimeMillis()
                        }
                        WatchProgress(
                            seriesId = PluginVideo.sid(pluginId, rawSid),
                            title = title.ifEmpty { rawSid },
                            cover = PluginOut.url(it.opt("cover")),
                            episodeIndex = maxOf(0, ep - 1),
                            episodeNumber = ep,
                            seconds = posMs / 1000.0,
                            duration = durMs / 1000.0,
                            updatedAt = updatedAt,
                        )
                    }
                    if (list.isNotEmpty()) {
                        withContext(Dispatchers.Main) { ia.library.mergeCloudWatchHistory(list) }
                        syncedHist = list.size
                    }
                } catch (e: Exception) {
                    firstErr = (e as? PluginException)?.friendly ?: e.message
                    ia.plugins.log(pluginId, "拉取观看历史失败：${e.message}")
                }
            }

            if (ia.plugins.hasCapability(pluginId, "accountFavorites") || ia.plugins.hasCapability(pluginId, "account")) {
                try {
                    val o = withContext(Dispatchers.IO) {
                        ia.plugins.video(pluginId).callRaw("accountFavorites", JSONObject().put("page", 1), 20.0)
                    }
                    val list = PluginOut.objs(o.opt("items"), 200).mapNotNull { it ->
                        val rawSid = PluginOut.s(it.opt("id") ?: it.opt("seriesId"), 120)
                        val title = PluginOut.s(it.opt("title"), 200)
                        if (rawSid.isEmpty() || title.isEmpty() || ContentFilter.isBlocked(listOf(title))) return@mapNotNull null
                        val cover = PluginOut.url(it.opt("cover"))
                        val upd = it.optLong("updatedAtMs", 0L).let { t -> if (t > 0L) t else System.currentTimeMillis() }
                        Triple(PluginVideo.sid(pluginId, rawSid), title to cover, upd)
                    }
                    if (list.isNotEmpty()) {
                        withContext(Dispatchers.Main) { ia.library.mergeCloudFavorites(list) }
                        syncedFav = list.size
                    }
                } catch (e: Exception) {
                    if (firstErr == null) firstErr = (e as? PluginException)?.friendly ?: e.message
                    ia.plugins.log(pluginId, "拉取云端收藏失败：${e.message}")
                }
            }

            var syncedPlaylists = 0
            if (ia.plugins.hasCapability(pluginId, "accountPlaylists")) {
                syncedPlaylists = runCatching { ia.musicStore.syncCloudPlaylists() }.getOrDefault(0)
            }

            withContext(Dispatchers.Main) {
                if (syncedHist > 0 || syncedFav > 0 || syncedPlaylists > 0) {
                    val parts = ArrayList<String>()
                    if (syncedHist > 0) parts += "历史 $syncedHist 条"
                    if (syncedFav > 0) parts += "收藏 $syncedFav 条"
                    if (syncedPlaylists > 0) parts += "歌单 $syncedPlaylists 个"
                    lastSyncNote[pluginId] = "已同步 " + parts.joinToString(" · ")
                } else if (firstErr != null && force) {
                    lastSyncNote[pluginId] = "同步未生效：$firstErr"
                } else if (force) {
                    lastSyncNote[pluginId] = "已是最新状态"
                }
            }
        } finally {
            withContext(Dispatchers.Main) { syncing.remove(pluginId) }
        }
    }

    fun reportProgressAsync(
        pluginId: String,
        seriesId: String,
        episodeId: String,
        episodeNumber: Int,
        positionMs: Long,
        durationMs: Long,
        accumulatedMs: Long,
        force: Boolean = false,
    ) {
        if (!isLoggedIn(pluginId) || seriesId.isEmpty() || episodeNumber <= 0 || positionMs <= 0L) return
        val plugins = IdjApp.instance.plugins
        if (!plugins.hasCapability(pluginId, "accountReportProgress") && !plugins.hasCapability(pluginId, "account")) return
        val key = "$pluginId:$seriesId:$episodeId"
        val now = System.currentTimeMillis()
        synchronized(lastReportedAt) {
            val prev = lastReportedAt[key] ?: 0L
            if (!force && now - prev < REPORT_THROTTLE_MS) return
            lastReportedAt[key] = now
        }
        scope.launch {
            try {
                val o = plugins.video(pluginId).callRaw(
                    "accountReportProgress",
                    JSONObject()
                        .put("seriesId", seriesId)
                        .put("episodeId", episodeId)
                        .put("episodeNumber", episodeNumber)
                        .put("positionMs", positionMs)
                        .put("durationMs", durationMs)
                        .put("accumulatedMs", maxOf(1000L, accumulatedMs)),
                    15.0,
                )
                val ok = o.optBoolean("ok", false)
                val msg = PluginOut.s(o.opt("message"), 120)
                withContext(Dispatchers.Main) {
                    if (ok) lastSyncNote[pluginId] = msg.ifEmpty { "已同步第 $episodeNumber 集" }
                    else if (msg.isNotEmpty()) lastSyncNote[pluginId] = "同步未生效（$msg）"
                }
            } catch (e: Exception) {
                plugins.log(pluginId, "上报进度失败：${e.message}")
            }
        }
    }

    fun syncFavoriteAsync(pluginId: String, seriesId: String, favorite: Boolean) {
        if (!isLoggedIn(pluginId) || seriesId.isEmpty()) return
        val plugins = IdjApp.instance.plugins
        if (!plugins.hasCapability(pluginId, "accountSetFavorite") && !plugins.hasCapability(pluginId, "account")) return
        scope.launch {
            try {
                plugins.video(pluginId).callRaw(
                    "accountSetFavorite",
                    JSONObject().put("seriesId", seriesId).put("favorite", favorite),
                    15.0,
                )
            } catch (e: Exception) {
                plugins.log(pluginId, "同步收藏失败：${e.message}")
            }
        }
    }

    suspend fun logout(pluginId: String) {
        val ia = IdjApp.instance
        withContext(Dispatchers.IO) {
            if (ia.plugins.hasCapability(pluginId, "accountLogout") || ia.plugins.hasCapability(pluginId, "account")) {
                runCatching { ia.plugins.video(pluginId).callRaw("accountLogout", JSONObject(), 10.0) }
            }
            ia.plugins.clearCookies(pluginId)
            val m = ia.plugins.manifest(pluginId)
            runCatching {
                val cm = CookieManager.getInstance()
                for (dom in m?.httpDomains.orEmpty()) {
                    val host = dom.removePrefix("*.")
                    val u = "https://$host/"
                    val existing = cm.getCookie(u) ?: continue
                    for (part in existing.split(';')) {
                        val name = part.substringBefore('=').trim()
                        if (name.isNotEmpty()) cm.setCookie(u, "$name=; Max-Age=0; Path=/")
                    }
                }
                cm.flush()
            }
        }
        withContext(Dispatchers.Main) {
            profiles.remove(pluginId)
            lastSyncNote.remove(pluginId)
            synchronized(lastPullAt) { lastPullAt.remove(pluginId) }
            saveProfiles()
        }
        if (ia.plugins.manifest(pluginId)?.typeRaw == "music") {
            runCatching { ia.musicStore.syncCloudPlaylists() }
        }
    }

    companion object {
        private const val KEY_PROFILES = "stv.plugin.account.profiles"
        private const val REPORT_THROTTLE_MS = 30_000L
        private const val PULL_THROTTLE_MS = 120_000L
    }
}
