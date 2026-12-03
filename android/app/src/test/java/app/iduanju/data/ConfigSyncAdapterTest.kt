package app.iduanju.data

import app.iduanju.core.sync.CanonicalJson
import app.iduanju.core.sync.SyncBaseline
import app.iduanju.core.sync.ThreeWayMerger
import app.iduanju.core.util.Base64Codec
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 归档 ⇄ 三方合并文档的纯 JSON 部分：分组与集合的建模、写回 R' 时的单一权威来源。 */
class ConfigSyncAdapterTest {
    private val merger = ThreeWayMerger()

    @Test
    fun nativePrefsBecomeCompleteGroupsWithoutOwnedOrLocalKeys() {
        val doc = ConfigDocExtractor.extract(archive(nativePrefs(), JSONObject()))
        val idj = doc.groups.getValue("android:idj")
        assertTrue(idj.isComplete)
        assertEquals(setOf("stv.danmaku.opacity", "stv.tg.filterMode"), idj.values.keys)
        assertEquals(setOf("lineChoice"), doc.groups.getValue("android:library").values.keys)
        assertEquals(setOf("reader.offset.s|u.3"), doc.groups.getValue("android:novel").values.keys)
        assertTrue("每个 prefs 文件都算完整快照", AppBackup.BACKUP_PREFS.all { doc.groups.containsKey("android:$it") })
        assertEquals(setOf("r1"), doc.collections.getValue("android:idj/stv.tg.rules").keys)
    }

    @Test
    fun portableCollectionsUseSharedIdsAndSkipCookies() {
        val doc = ConfigDocExtractor.extract(archive(nativePrefs(), portable()))
        assertEquals(listOf("a", "b"), doc.collections.getValue("cmsSites").keys.toList())
        assertFalse(doc.collections.getValue("pluginBundles").getValue("p1").containsKey("cookies"))
        assertEquals(setOf("f1"), doc.collections.getValue("homeFolders").keys)
        assertFalse(doc.groups.getValue("homePrefs").isComplete)
        assertFalse(doc.groups.getValue("homePrefs").values.containsKey("homeFolders"))
        assertEquals("true", doc.groups.getValue("portable").values["adStripEnabled"])
    }

    /** 用户报告的单设备场景：首次同步后本机关掉去广告、停用一个采集站，云端还是旧值，同步后不能被还原。 */
    @Test
    fun localChangeSurvivesStaleRemote() {
        val remote = archive(nativePrefs(), portable())
        val base = SyncBaseline.hash(ConfigDocExtractor.extract(remote))
        val localPortable = portable().put("adStripEnabled", false)
        localPortable.getJSONArray("cmsSites").getJSONObject(0).put("enabled", false)
        val local = ConfigDocExtractor.extract(archive(nativePrefs(), localPortable))
        val merged = merger.merge(local, base, ConfigDocExtractor.extract(remote), NOW)
        ConfigDocWriter.apply(remote, merged)
        val written = remote.getJSONObject("portable")
        assertFalse(written.getBoolean("adStripEnabled"))
        assertFalse(written.getJSONArray("cmsSites").getJSONObject(0).getBoolean("enabled"))
    }

    @Test
    fun writeBackKeepsSingleAuthorityAndTombstones() {
        val remote = archive(nativePrefs(), portable())
        val local = ConfigDocExtractor.extract(archive(nativePrefs(), portable().put("cmsSites", JSONArray().put(site("a")))))
        val base = SyncBaseline.hash(ConfigDocExtractor.extract(remote))
        val merged = merger.merge(local, base, ConfigDocExtractor.extract(remote), NOW)
        ConfigDocWriter.apply(remote, merged)

        val portable = remote.getJSONObject("portable")
        assertEquals(1, portable.getJSONArray("cmsSites").length())
        assertEquals(NOW, portable.getJSONObject("configTombstones").getJSONObject("cmsSites").getLong("b"))
        assertEquals("cookies 沿用云端，交给原有的 cookie 合并", 1, portable.getJSONArray("pluginBundles").getJSONObject(0).getJSONArray("cookies").length())
        val pluginFiles = remote.getJSONObject("pluginFiles")
        assertFalse("与 pluginBundles 同 id 的目录不再覆盖", pluginFiles.has("p1"))
        assertTrue(pluginFiles.has("big"))

        val idj = decodeNative(remote).getJSONObject("idj")
        assertFalse("采集站只认 portable", idj.has("stv.cms.sites"))
        assertFalse(idj.has("gate.adult"))
        assertFalse(idj.has("stv.tg.rules"))
        assertTrue("时间戳键原样保留", idj.has("stv.manga.favorites"))
        assertEquals(listOf("big"), pluginIndexIds(idj))
        assertTrue(decodeNative(remote).getJSONObject("library").has("history"))
    }

    @Test
    fun remoteTombstoneDeletesUntouchedLocalItem() {
        val remotePortable = portable().put("cmsSites", JSONArray().put(site("a")))
            .put("configTombstones", JSONObject().put("cmsSites", JSONObject().put("b", NOW - 1)))
        val remote = archive(nativePrefs(), remotePortable)
        val localDoc = ConfigDocExtractor.extract(archive(nativePrefs(), portable()))
        val merged = merger.merge(localDoc, null, ConfigDocExtractor.extract(remote), NOW)
        assertNull(merged.item("cmsSites", "b"))
        ConfigDocWriter.apply(remote, merged)
        assertEquals(1, remote.getJSONObject("portable").getJSONArray("cmsSites").length())
    }

    private fun nativePrefs(): JSONObject = JSONObject()
        .put("idj", JSONObject()
            .put("stv.cms.sites", stringEntry(JSONArray().put(site("a")).toString()))
            .put("stv.plugins.index", stringEntry(JSONArray().put(JSONObject().put("id", "p1")).put(JSONObject().put("id", "big")).toString()))
            .put("stv.tg.rules", stringEntry(JSONArray().put(JSONObject().put("id", "r1").put("pattern", "x")).toString()))
            .put("stv.tg.filterMode", stringEntry("fold"))
            .put("gate.adult", JSONObject().put("t", "b").put("v", true))
            .put("stv.danmaku.opacity", JSONObject().put("t", "f").put("v", 0.5))
            .put("stv.onboarding.done", JSONObject().put("t", "b").put("v", true))
            .put("stv.manga.favorites", stringEntry("[]")))
        .put("library", JSONObject()
            .put("history", stringEntry("[]"))
            .put("lineChoice", stringEntry("{}")))
        .put("novel", JSONObject()
            .put("reader.time.s|u", JSONObject().put("t", "l").put("v", 1000))
            .put("reader.offset.s|u.3", JSONObject().put("t", "i").put("v", 42))
            .put("rankSource", stringEntry("x")))

    private fun portable(): JSONObject = JSONObject()
        .put("cmsSites", JSONArray().put(site("a")).put(site("b")))
        .put("pluginBundles", JSONArray().put(JSONObject().put("id", "p1").put("enabled", true).put("bundleText", "{}")
            .put("cookies", JSONArray().put(JSONObject().put("name", "sid")))))
        .put("homePrefs", JSONObject().put("homeOrder", JSONArray().put("x")).put("homeHidden", JSONArray())
            .put("homeFolders", JSONArray().put(JSONObject().put("id", "f1").put("name", "F"))))
        .put("adStripEnabled", true)
        .put("adultUnlocked", false)

    private fun site(key: String): JSONObject = JSONObject().put("key", key).put("name", key.uppercase()).put("api", "http://$key").put("enabled", true)

    private fun stringEntry(text: String): JSONObject = JSONObject().put("t", "s").put("v", text)

    private fun archive(native: JSONObject, portable: JSONObject): JSONObject = JSONObject()
        .put("magic", AppBackup.MAGIC_STRING)
        .put("portable", portable)
        .put("androidPrefsBase64", Base64Codec.encode(native.toString().toByteArray()))
        .put("pluginFiles", JSONObject().put("p1", JSONObject().put("bundle.idjplugin", "e30=")).put("big", JSONObject().put("bundle.idjplugin", "e30=")))

    private fun decodeNative(root: JSONObject): JSONObject = JSONObject(String(Base64Codec.decode(root.getString("androidPrefsBase64"))))

    private fun pluginIndexIds(idj: JSONObject): List<String> {
        val index = JSONArray(idj.getJSONObject("stv.plugins.index").getString("v"))
        return (0 until index.length()).map { index.getJSONObject(it).getString("id") }
    }

    private companion object {
        const val NOW = 1_800_000_000_000L
        init {
            // 确认单测 classpath 上是 org.json 的真实实现，而不是 android.jar 的桩
            CanonicalJson.of(JSONObject().put("probe", 1))
        }
    }
}
