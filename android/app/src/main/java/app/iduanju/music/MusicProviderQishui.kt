package app.iduanju.music

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.math.BigInteger
import java.net.Proxy
import java.net.URLEncoder
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.interfaces.RSAPublicKey
import java.security.spec.X509EncodedKeySpec
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

import app.iduanju.music.MusicProviderHub.ChartCacheEntry
import app.iduanju.music.MusicProviderHub.DailyRecCacheEntry
import app.iduanju.music.MusicProviderHub.DailyRecResult
import app.iduanju.music.MusicProviderHub.PersonalFMResult
import app.iduanju.music.MusicProviderHub.QishuiQRPoll
import app.iduanju.music.MusicProviderHub.QishuiQRSession
import app.iduanju.music.MusicProviderHub.QishuiSEOResult
import app.iduanju.music.MusicProviderHub.RecPlCacheEntry
import app.iduanju.music.MusicProviderHub.RecommendPlaylistsResult
import app.iduanju.music.MusicProviderHub.ResolvedAudio

internal fun MusicProviderHub.qishuiCoverUrl(obj: Any?): String {
    if (obj is String) return secureHttps(obj)
    val dict = obj as? JSONObject ?: return ""
    val uri = dict.optString("uri").trim()
    val urls = dict.optJSONArray("urls")
    val first = urls?.optString(0)?.trim().orEmpty()
    if (first.isNotEmpty() && uri.isNotEmpty()) {
        val base = secureHttps(first + uri)
        return if (base.contains("~")) base else "$base~c5_500x500.jpeg"
    }
    return secureHttps(dict.optString("url"))
}

internal fun MusicProviderHub.parseQishuiTrack(tr: JSONObject): MusicTrack? {
    val tid = tr.opt("id")?.toString()?.trim().orEmpty()
    val title = tr.optString("name").trim()
    if (tid.isEmpty() || title.isEmpty()) return null
    val arArr = tr.optJSONArray("artists")
    val artists = buildList {
        if (arArr != null) {
            for (i in 0 until arArr.length()) {
                val a = arArr.optJSONObject(i) ?: continue
                val n = a.optString("name").trim().ifBlank { a.optJSONObject("user_info")?.optString("nickname")?.trim().orEmpty() }
                if (n.isNotEmpty()) add(n)
            }
        }
    }.joinToString(" / ").ifEmpty { "汽水音乐人" }
    val alb = tr.optJSONObject("album")
    val cover = qishuiCoverUrl(alb?.opt("url_cover") ?: tr.opt("url_cover"))
    val rawDur = tr.optDouble("duration", 210_000.0)
    val durSec = if (rawDur > 1000.0) rawDur / 1000.0 else rawDur
    val brArr = tr.optJSONArray("bit_rates")
    val qBadge = run {
        var hasLossless = false
        var maxBr = 0
        if (brArr != null) {
            for (i in 0 until brArr.length()) {
                val b = brArr.optJSONObject(i) ?: continue
                if (b.optString("quality").lowercase(Locale.ROOT).contains("lossless")) hasLossless = true
                val v = b.optInt("br", 0)
                if (v > maxBr) maxBr = v
            }
        }
        val kbps = if (maxBr > 2000) maxBr / 1000 else maxBr
        when {
            hasLossless -> "FLAC 无损"
            kbps >= 290 -> "AAC 320k"
            kbps >= 200 -> "AAC 256k"
            kbps >= 100 -> "AAC 128k"
            kbps > 0 -> "AAC ${kbps}k"
            else -> "AAC 256k"
        }
    }
    return MusicTrack(
        id = "qishui:$tid",
        title = title,
        artist = artists,
        album = alb?.optString("name").orEmpty(),
        coverURL = cover,
        duration = durSec.coerceAtLeast(20.0),
        sourceId = MusicSourceKind.QISHUI.id,
        sourceTrackId = tid,
        qualityLabel = qBadge,
        entitlementName = MusicEntitlement.FULL.name,
    )
}

internal suspend fun MusicProviderHub.fetchQishuiCharts(): List<MusicChart> = coroutineScope {
    val json = postJson(
        "https://beta-luna.douyin.com/luna/discover/mix",
        """{"count":10}""",
        mapOf("User-Agent" to "Luna/19.1.0 Android"),
    ) ?: return@coroutineScope emptyList()
    val blocks = json.optJSONArray("inner_block") ?: return@coroutineScope emptyList()
    val specs = mutableListOf<Triple<String, String, String>>()
    for (i in 0 until blocks.length()) {
        val b = blocks.optJSONObject(i) ?: continue
        val resArr = b.optJSONArray("resources") ?: continue
        for (j in 0 until resArr.length()) {
            val pl = resArr.optJSONObject(j)?.optJSONObject("entity")?.optJSONObject("playlist") ?: continue
            val pid = pl.opt("id")?.toString()?.trim().orEmpty()
            if (pid.isEmpty() || specs.any { it.first == pid }) continue
            val title = pl.optString("title").trim().ifBlank { b.optString("title").trim() }.ifBlank { "汽水精选" }
            specs += Triple(pid, title, qishuiCoverUrl(pl.opt("url_cover")))
            if (specs.size >= 4) break
        }
        if (specs.size >= 4) break
    }
    val charts = specs.map { (pid, title, cover) ->
        async {
            val detail = postJson(
                "https://beta-luna.douyin.com/luna/playlist/detail",
                JSONObject().apply { put("playlist_id", pid); put("count", 25) }.toString(),
                mapOf("User-Agent" to "Luna/19.1.0 Android"),
            ) ?: return@async null
            val mres = detail.optJSONArray("media_resources") ?: return@async null
            val tracks = buildList {
                for (k in 0 until mres.length()) {
                    val item = mres.optJSONObject(k) ?: continue
                    val ent = item.optJSONObject("entity")
                    val tr = ent?.optJSONObject("track_wrapper")?.optJSONObject("track")
                        ?: ent?.optJSONObject("track")
                        ?: item.optJSONObject("track")
                        ?: continue
                    parseQishuiTrack(tr)?.let(::add)
                }
            }
            if (tracks.isEmpty()) return@async null
            val covers = tracks.take(3).map { it.coverURL }.filter { it.isNotBlank() }.ifEmpty {
                if (cover.isNotBlank()) listOf(cover) else emptyList()
            }
            MusicChart(
                id = "qishui:$pid",
                name = title,
                subtitle = "汽水发现推荐",
                sourceId = MusicSourceKind.QISHUI.id,
                updatedLabel = "今日精选 · 汽水音乐",
                coverURLs = covers,
                tracks = tracks,
            )
        }
    }.awaitAll().filterNotNull()
    val all = charts.flatMap { it.tracks }
    if (all.isNotEmpty()) cachedQishuiDiscoverTracks = all
    charts
}

internal fun MusicProviderHub.searchQishui(query: String, cookie: String?): List<MusicTrack> {
    if (!cookie.isNullOrBlank()) {
        val devDigits = stableDeviceId.filter(Char::isDigit)
        val devId = if (devDigits.length >= 16) devDigits.take(16) else "7392817263541209"
        val params = linkedMapOf(
            "aid" to "386088", "app_name" to "luna_pc", "region" to "cn", "geo_region" to "cn", "os_region" to "cn",
            "device_id" to devId, "iid" to devId, "version_name" to "3.0.0", "version_code" to "30000000",
            "channel" to "official", "build_mode" to "master", "ac" to "wifi", "tz_name" to "Asia/Shanghai",
            "device_platform" to "windows", "device_type" to "Windows", "os_version" to "Windows 11",
            "fp" to devId, "q" to query, "cursor" to "0", "search_method" to "input",
        )
        val json = getJson(
            "https://api.qishui.com/luna/pc/search/track?${kugouQuery(params)}",
            mapOf("User-Agent" to "LunaPC/3.0.0(290101097)", "Cookie" to cookie),
        )
        val groups = json?.optJSONArray("result_groups")
        if (groups != null) {
            val out = mutableListOf<MusicTrack>()
            for (i in 0 until groups.length()) {
                val data = groups.optJSONObject(i)?.optJSONArray("data") ?: continue
                for (j in 0 until data.length()) {
                    val item = data.optJSONObject(j) ?: continue
                    val ent = item.optJSONObject("entity")
                    val tr = ent?.optJSONObject("track")
                        ?: ent?.optJSONObject("track_wrapper")?.optJSONObject("track")
                        ?: item.optJSONObject("track")
                        ?: continue
                    parseQishuiTrack(tr)?.let { out += it }
                }
            }
            if (out.isNotEmpty()) return out
        }
    }
    val lower = query.lowercase(Locale.ROOT)
    return cachedQishuiDiscoverTracks.filter {
        it.title.lowercase(Locale.ROOT).contains(lower) ||
            it.artist.lowercase(Locale.ROOT).contains(lower) ||
            it.album.lowercase(Locale.ROOT).contains(lower)
    }
}


internal fun MusicProviderHub.fetchQishuiSEOTrack(
    trackId: String,
    cookie: String?,
    preferredQuality: MusicAudioQuality = MusicAudioQuality.HIRES,
    expectedDurationSec: Double = 0.0,
): QishuiSEOResult? {
    val hdrs = buildMap {
        put("User-Agent", DESKTOP_UA)
        if (!cookie.isNullOrBlank()) put("Cookie", cookie)
    }
    val json = getJson("https://beta-luna.douyin.com/luna/h5/seo_track?track_id=${enc(trackId)}&device_platform=web", hdrs)
        ?: return null
    val lyric = json.optJSONObject("lyric")?.optString("content")?.takeIf { it.isNotBlank() }
    val trackObj = json.optJSONObject("seo_track")?.optJSONObject("track") ?: json.optJSONObject("track")
    val rawFullDur = trackObj?.optDouble("duration", 0.0) ?: 0.0
    val fullDur = if (rawFullDur > 1000.0) rawFullDur / 1000.0 else maxOf(rawFullDur, expectedDurationSec)
    val previewVid = trackObj?.optJSONObject("preview")?.optString("vid")?.takeIf { it.isNotBlank() }
        ?: trackObj?.optJSONObject("audition_info")?.optString("vid")?.takeIf { it.isNotBlank() }
        ?: ""

    val vmStr = json.optJSONObject("track_player")?.optString("video_model").orEmpty()
    if (vmStr.isNotBlank()) {
        val vm = runCatching { JSONObject(vmStr) }.getOrNull()
        val vlist = vm?.optJSONArray("video_list")
        if (vm != null && vlist != null && vlist.length() > 0) {
            data class Cand(val url: String, val qKey: String, val codec: String, val vtype: String, val kbps: Int, val sr: Int)
            val cands = buildList {
                for (i in 0 until vlist.length()) {
                    val item = vlist.optJSONObject(i) ?: continue
                    val u = item.optString("main_url").trim().ifBlank { item.optString("backup_url").trim() }
                    if (u.isEmpty()) continue
                    val meta = item.optJSONObject("video_meta")
                    val qKey = meta?.optString("quality").orEmpty().ifBlank { item.optString("quality") }.lowercase(Locale.ROOT)
                    val codec = meta?.optString("codec_type", "aac").orEmpty().uppercase(Locale.ROOT)
                    val vtype = meta?.optString("vtype", "m4a").orEmpty().uppercase(Locale.ROOT)
                    val rawBr = meta?.optInt("real_bitrate", meta.optInt("bitrate", 0)) ?: 0
                    val kbps = if (rawBr > 2000) kotlin.math.round(rawBr / 1000.0).toInt() else rawBr
                    val sr = meta?.optString("audio_sample_rate")?.toIntOrNull() ?: meta?.optInt("audio_sample_rate", 44100) ?: 44100
                    add(Cand(u, qKey, codec, vtype, kbps, sr))
                }
            }
            if (cands.isNotEmpty()) {
                fun pick(order: List<String>) = order.firstNotNullOfOrNull { k -> cands.firstOrNull { it.qKey == k } }
                val chosen = when (preferredQuality) {
                    MusicAudioQuality.HIRES, MusicAudioQuality.LOSSLESS ->
                        pick(listOf("spatial", "lossless", "highest", "higher", "medium")) ?: cands.maxBy { it.kbps }
                    MusicAudioQuality.EXHIGH ->
                        pick(listOf("highest", "higher", "medium")) ?: cands.maxBy { it.kbps }
                    MusicAudioQuality.STANDARD ->
                        pick(listOf("higher", "medium", "highest")) ?: cands.minBy { it.kbps }
                }
                val vmVid = vm.optString("video_id")
                val vmDur = vm.optDouble("video_duration", 0.0)
                val isPreview = (previewVid.isNotEmpty() && previewVid == vmVid) ||
                    (fullDur > 60.0 && vmDur > 1.0 && vmDur <= 65.0 && vmDur < fullDur * 0.65)
                val srText = if (chosen.sr >= 48000) {
                    if (chosen.sr % 1000 == 0) " · ${chosen.sr / 1000}kHz" else String.format(Locale.US, " · %.1fkHz", chosen.sr / 1000.0)
                } else ""
                val base = if (chosen.qKey.contains("lossless") || chosen.vtype == "FLAC" || chosen.codec == "FLAC" || chosen.kbps >= 700) {
                    if (chosen.kbps > 0) "FLAC 无损 · ${chosen.kbps}k$srText" else "FLAC 无损$srText"
                } else {
                    val cName = chosen.codec.ifBlank { chosen.vtype }
                    val brText = if (chosen.kbps > 0) "${chosen.kbps}k" else when (chosen.qKey) {
                        "highest" -> "256k"; "higher" -> "128k"; else -> "64k"
                    }
                    "$cName $brText$srText"
                }
                val finalLabel = if (isPreview) "$base · ${kotlin.math.round(if (vmDur > 1) vmDur else 30.0).toInt().coerceAtLeast(15)}s试听" else base
                return QishuiSEOResult(chosen.url, finalLabel, isPreview, vmDur, lyric)
            }
        }
    }
    return QishuiSEOResult(null, "AAC", false, 0.0, lyric)
}

internal fun MusicProviderHub.resolveQishuiStream(
    trackId: String,
    cookie: String?,
    preferredQuality: MusicAudioQuality = MusicAudioQuality.HIRES,
    expectedDurationSec: Double = 0.0,
): ResolvedAudio? {
    if (trackId.isBlank()) return null
    val seo = fetchQishuiSEOTrack(trackId, cookie, preferredQuality, expectedDurationSec)
    val u = seo?.audioUrl
    if (!u.isNullOrBlank()) {
        return ResolvedAudio(
            url = secureHttps(u),
            headers = emptyMap(),
            actualSource = MusicSourceKind.QISHUI,
            qualityLabel = seo.qualityLabel,
            entitlement = if (seo.isPreview) MusicEntitlement.PREVIEW else MusicEntitlement.FULL,
            isCached = false,
        )
    }
    return null
}

suspend fun MusicProviderHub.createQishuiQR(): QishuiQRSession? = withContext(Dispatchers.IO) {
    val qp = linkedMapOf(
        "passport_jssdk_version" to "2.4.13", "passport_jssdk_type" to "normal",
        "is_from_ttaccountsdk" to "1", "aid" to "386088", "next" to "https://api.qishui.com",
        "need_logo" to "false", "need_short_url" to "false", "is_new_login" to "1",
    )
    val req = Request.Builder()
        .url("https://api.qishui.com/passport/web/get_qrcode/?${kugouQuery(qp)}")
        .header("User-Agent", DESKTOP_UA)
        .build()
    runCatching {
        client.newCall(req).execute().use { resp ->
            val data = JSONObject(resp.body?.string().orEmpty()).optJSONObject("data") ?: return@use null
            val token = data.optString("token").takeIf { it.isNotBlank() } ?: return@use null
            val qrIdx = data.optString("qrcode_index_url").orEmpty()
            val tokenFromUrl = runCatching { android.net.Uri.parse(qrIdx).getQueryParameter("token") }.getOrNull()
            val scanToken = if (!tokenFromUrl.isNullOrBlank()) tokenFromUrl else token
            // Official Qishui PC client builds `light/invoke/scan_login` QR (Passport's raw PNG points to 404 `sdk-next`).
            val scanLoginUrl = "https://bff-pc.qishui.com/light/invoke/scan_login?token=${enc(scanToken)}&os=Windows&computer_name=iDuanJu"
            val initCk = resp.headers("Set-Cookie")
                .mapNotNull { it.substringBefore(';').trim().takeIf { p -> p.contains('=') } }
                .joinToString("; ")
            QishuiQRSession(token = token, imageBase64 = null, qrText = scanLoginUrl, initialCookie = initCk)
        }
    }.getOrNull()
}

internal fun MusicProviderHub.parseCookiePairs(raw: String): LinkedHashMap<String, String> {
    val out = LinkedHashMap<String, String>()
    for (part in raw.split(';')) {
        val p = part.trim()
        val eq = p.indexOf('=')
        if (eq > 0) {
            val k = p.substring(0, eq).trim()
            val v = p.substring(eq + 1).trim()
            if (k.isNotEmpty() && v.isNotEmpty()) out[k] = v
        }
    }
    return out
}

internal fun MusicProviderHub.followQishuiRedirectsCollectingCookies(startUrl: String, jar: LinkedHashMap<String, String>) {
    val noRedir = client.newBuilder().followRedirects(false).followSslRedirects(false).build()
    var current = startUrl.trim()
    for (hop in 0 until 8) {
        if (current.isEmpty()) break
        val rb = Request.Builder().url(current).header("User-Agent", DESKTOP_UA)
        val ck = jar.entries.joinToString("; ") { "${it.key}=${it.value}" }
        if (ck.isNotEmpty()) rb.header("Cookie", ck)
        val next = runCatching {
            noRedir.newCall(rb.build()).execute().use { resp ->
                for (sc in resp.headers("Set-Cookie")) {
                    val p = sc.substringBefore(';').trim()
                    val eq = p.indexOf('=')
                    if (eq > 0) {
                        val k = p.substring(0, eq).trim()
                        val v = p.substring(eq + 1).trim()
                        if (k.isNotEmpty() && v.isNotEmpty()) jar[k] = v
                    }
                }
                val loc = resp.header("Location")
                if (resp.code in 300..399 && !loc.isNullOrBlank()) {
                    java.net.URL(java.net.URL(current), loc).toString()
                } else null
            }
        }.getOrNull()
        if (next.isNullOrBlank()) break
        current = next
    }
}

suspend fun MusicProviderHub.pollQishuiQR(session: QishuiQRSession): QishuiQRPoll = withContext(Dispatchers.IO) {
    val qp = linkedMapOf(
        "passport_jssdk_version" to "2.4.13", "passport_jssdk_type" to "normal",
        "is_from_ttaccountsdk" to "1", "aid" to "386088", "iid" to "27960026095955",
    )
    val bodyMap = linkedMapOf(
        "need_logo" to "false", "need_short_url" to "false", "is_frontier" to "false",
        "token" to session.token, "is_new_login" to "1", "next" to "https://api.qishui.com",
    )
    val form = kugouQuery(bodyMap)
    val postReq = Request.Builder()
        .url("https://api.qishui.com/passport/web/check_qrconnect/?${kugouQuery(qp)}")
        .post(form.toRequestBody("application/x-www-form-urlencoded".toMediaType()))
        .header("User-Agent", DESKTOP_UA)
        .apply { if (session.initialCookie.isNotBlank()) header("Cookie", session.initialCookie) }
        .build()
    runCatching {
        val pair: Pair<JSONObject?, List<String>> = runCatching {
            client.newCall(postReq).execute().use { resp ->
                val bodyStr = resp.body?.string().orEmpty()
                val j = runCatching { JSONObject(bodyStr) }.getOrNull()
                if (resp.isSuccessful && j != null) j to resp.headers("Set-Cookie") else null to emptyList()
            }
        }.getOrDefault(null to emptyList()).let { firstTry ->
            if (firstTry.first != null) firstTry
            else {
                val getParams = LinkedHashMap(qp).apply { putAll(bodyMap) }
                val getReq = Request.Builder()
                    .url("https://api.qishui.com/passport/web/check_qrconnect/?${kugouQuery(getParams)}")
                    .header("User-Agent", DESKTOP_UA)
                    .apply { if (session.initialCookie.isNotBlank()) header("Cookie", session.initialCookie) }
                    .build()
                client.newCall(getReq).execute().use { resp ->
                    runCatching { JSONObject(resp.body?.string().orEmpty()) }.getOrNull() to resp.headers("Set-Cookie")
                }
            }
        }
        val d = pair.first?.optJSONObject("data") ?: return@runCatching QishuiQRPoll.Waiting
        val errCode = d.optInt("error_code", 0)
        if (errCode == 2046) return@runCatching QishuiQRPoll.Scanned
        if (errCode == 7) return@runCatching QishuiQRPoll.Waiting
        when (d.optString("status").trim().lowercase(Locale.ROOT)) {
            "new", "waiting", "" -> QishuiQRPoll.Waiting
            "1", "scanned" -> QishuiQRPoll.Scanned
            "2", "5", "expired" -> QishuiQRPoll.Expired
            "refused", "canceled" -> QishuiQRPoll.Refused
            "3", "confirmed", "success" -> {
                val jar = parseCookiePairs(session.initialCookie)
                for (sc in pair.second) {
                    val p = sc.substringBefore(';').trim()
                    val idx = p.indexOf('=')
                    if (idx > 0) {
                        val k = p.substring(0, idx).trim()
                        val v = p.substring(idx + 1).trim()
                        if (k.isNotEmpty() && v.isNotEmpty()) jar[k] = v
                    }
                }
                d.optString("sessionid").takeIf { it.isNotBlank() }?.let { jar["sessionid"] = it }
                val redir = d.optString("redirect_url").ifBlank { d.optString("redirectUrl") }.trim()
                if (redir.isNotEmpty()) {
                    followQishuiRedirectsCollectingCookies(redir, jar)
                }
                if (jar["sessionid"].isNullOrBlank() && !jar["sessionid_ss"].isNullOrBlank()) {
                    jar["sessionid"] = jar["sessionid_ss"]!!
                }
                val merged = jar.entries.joinToString("; ") { "${it.key}=${it.value}" }
                if (merged.isBlank()) return@runCatching QishuiQRPoll.Failed("已确认但未收到汽水 Cookie，请改用桌面网页")
                val acc = fetchQishuiAccount(merged)
                QishuiQRPoll.Authorized(merged, acc?.first, acc?.second)
            }
            else -> QishuiQRPoll.Waiting
        }
    }.getOrElse { QishuiQRPoll.Failed("网络波动，等待重试…") }
}

suspend fun MusicProviderHub.fetchQishuiAccount(cookie: String): Pair<String, String>? = withContext(Dispatchers.IO) {
    val json = getJson(
        "https://api.qishui.com/luna/pc/me?aid=386088",
        mapOf("User-Agent" to "LunaPC/3.0.0(290101097)", "Cookie" to cookie),
    ) ?: return@withContext null
    val info = json.optJSONObject("my_info") ?: json.optJSONObject("user") ?: json
    val nick = info.optString("nickname").trim().ifBlank { info.optString("name").trim() }
    val avatar = qishuiCoverUrl(info.opt("avatar_url") ?: info.opt("medium_avatar_url") ?: info.opt("thumb_avatar_url"))
    if (nick.isNotEmpty()) nick to avatar else null
}

suspend fun MusicProviderHub.fetchArtistDetail(name: String, artistId: String?, sourceId: String, coverHint: String = ""): MusicArtistDetail = withContext(Dispatchers.IO) {
    for (rec in app.iduanju.IdjApp.instance.plugins.musicPlugins("artist")) {
        runCatching { PluginMusic(rec.id).artist(artistId, name) }.getOrNull()?.let { return@withContext it }
    }
    val fallback = searchAll(name, listOf(MusicSourceKind.PLUGIN), emptyList())
    MusicArtistDetail(artistId ?: name, name, sourceId, coverHint.ifBlank { fallback.firstOrNull()?.coverURL.orEmpty() }, "", fallback, emptyList())
}

suspend fun MusicProviderHub.fetchAlbumDetail(name: String, albumId: String?, artist: String, artistId: String?, sourceId: String, coverHint: String = ""): MusicAlbumDetail = withContext(Dispatchers.IO) {
    for (rec in app.iduanju.IdjApp.instance.plugins.musicPlugins("album")) {
        runCatching { PluginMusic(rec.id).album(albumId, name, artist) }.getOrNull()?.let { return@withContext it }
    }
    val fallback = searchAll("$name $artist", listOf(MusicSourceKind.PLUGIN), emptyList())
    MusicAlbumDetail(albumId ?: name, name, artist, artistId, sourceId, coverHint.ifBlank { fallback.firstOrNull()?.coverURL.orEmpty() }, null, null, "", fallback)
}

suspend fun MusicProviderHub.findAlternatives(
    track: MusicTrack,
    nasTracks: List<MusicTrack>,
    cookies: Map<MusicSourceKind, String>,
): List<MusicAlternative> = withContext(Dispatchers.IO) {
    val ia = app.iduanju.IdjApp.instance
    val prefQ = ia.musicStore.settings.preferredQuality
    val lxEnabled = runCatching { ia.lxMusicStore.snapshotForResolver().first }.getOrDefault(emptyList())
    val idjPlugins = ia.plugins.musicPlugins("search")
    val mfPlugins = ia.musicFreeStore.enabledPlugins("search")

    val found = coroutineScope {
        val jobs = ArrayList<kotlinx.coroutines.Deferred<MusicAlternative?>>()

        // 1. Personal NAS match
        bestMatch(track, nasTracks)?.let { m ->
            m.streamURL?.takeIf { it.isNotBlank() }?.let { u ->
                jobs += async {
                    MusicAlternative(
                        id = "alt-nas-${m.id}",
                        source = m.source,
                        track = m,
                        qualityLabel = "NAS 原声 · ${m.qualityLabel}",
                        entitlement = MusicEntitlement.FULL,
                        streamURL = u,
                        sourceLabel = m.sourceDisplayLabel.ifBlank { "个人 NAS" },
                    )
                }
            }
        }

        // 2. Each enabled LX Music custom source probed individually in parallel
        for (cfg in lxEnabled) {
            jobs += async {
                val res = runCatching { LXMusicRuntime.resolveFromSource(cfg, track, prefQ, requireEnabled = true) }.getOrNull()
                    ?: return@async null
                MusicAlternative(
                    id = "alt-lx-${cfg.id}-${track.id}",
                    source = track.source,
                    track = track,
                    qualityLabel = res.qualityLabel,
                    entitlement = res.entitlement,
                    streamURL = res.url,
                    headers = res.headers,
                    sourceLabel = "洛雪 · ${cfg.name}",
                    lxSourceId = cfg.id,
                )
            }
        }

        // 3. Enabled idj1 music plugins in parallel
        for (rec in idjPlugins) {
            jobs += async {
                val prov = PluginMusic(rec.id)
                val cand = if (track.pluginId == rec.id) track else {
                    bestMatch(track, runCatching { prov.search("${track.title} ${track.primaryArtistName}", 6) }.getOrDefault(emptyList()))
                } ?: return@async null
                val res = runCatching { prov.play(cand, prefQ) }.getOrNull() ?: return@async null
                MusicAlternative(
                    id = "alt-plg-${rec.id}-${cand.id}",
                    source = MusicSourceKind.fromPluginId(rec.id) ?: MusicSourceKind.PLUGIN,
                    track = cand,
                    qualityLabel = res.qualityLabel,
                    entitlement = res.entitlement,
                    streamURL = res.url,
                    headers = res.headers,
                    sourceLabel = rec.name,
                )
            }
        }

        // 4. Enabled MusicFree plugins in parallel
        for (mf in mfPlugins) {
            jobs += async {
                val cand = if (track.pluginId == mf.pluginID) track else {
                    bestMatch(track, runCatching { MusicFreeRuntime.search(mf, "${track.title} ${track.primaryArtistName}", 1, 6) }.getOrDefault(emptyList()))
                } ?: return@async null
                val res = runCatching { MusicFreeRuntime.resolveAudio(mf, cand, prefQ) }.getOrNull() ?: return@async null
                MusicAlternative(
                    id = "alt-mf-${mf.id}-${cand.id}",
                    source = MusicSourceKind.PLUGIN,
                    track = cand,
                    qualityLabel = res.qualityLabel,
                    entitlement = res.entitlement,
                    streamURL = res.url,
                    headers = res.headers,
                    sourceLabel = "MusicFree · ${mf.name}",
                )
            }
        }

        jobs.mapNotNull { runCatching { it.await() }.getOrNull() }
    }

    val seen = HashSet<String>()
    found
        .filter { it.streamURL.isNotBlank() && seen.add(it.streamURL) }
        .sortedWith(
            compareBy<MusicAlternative>(
                { if (it.entitlement == MusicEntitlement.FULL) 0 else 1 },
                { if (it.source.isNAS) 0 else if (it.lxSourceId != null) 1 else 2 },
            ),
        )
}

