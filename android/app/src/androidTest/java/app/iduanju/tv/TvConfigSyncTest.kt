package app.iduanju.tv

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.iduanju.IdjApp
import app.iduanju.core.cms.CMSSite
import app.iduanju.core.hls.HLSAdFilter
import app.iduanju.data.AppBackup
import app.iduanju.data.WebDAVSync
import app.iduanju.tv.support.MockWebDav
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

private const val USERNAME = "demo@tv.com"
private const val PASSWORD = "pass"
private const val SITE_A = "idjsynctesta"
private const val SITE_B = "idjsynctestb"
private const val REMOTE_NAME = "另一台设备改的名字"
private const val MAX_ROUNDS = 3

/**
 * WebDAV 配置三方合并（shared/sync/README.md）在电视端的端到端场景：
 * a 单设备复现「旧配置覆盖新配置」；b 云端改了配置时本机采用；c 云端删除记录生效；d If-Match 与 412 重试。
 * 直接调用 WebDAVSync，服务器用进程内的 MockWebDav。
 */
@RunWith(AndroidJUnit4::class)
class TvConfigSyncTest {
    private val app get() = IdjApp.instance
    private val sync get() = app.webdav
    private lateinit var dav: MockWebDav
    private var savedAdStrip = true

    @Before fun setUp() {
        sync.clearConfig()
        savedAdStrip = app.settings.adStripEnabled
        removeTestSites()
        dav = MockWebDav(USERNAME, PASSWORD)
        dav.seed(cloudArchive())
        sync.serverURL = dav.start()
        sync.username = USERNAME
        sync.password = PASSWORD
        sync.saveConfig()
    }

    @After fun tearDown() {
        sync.clearConfig()
        removeTestSites()
        app.settings.adStripEnabled = savedAdStrip
        HLSAdFilter.enabled = savedAdStrip
        dav.shutdown()
    }

    /** a. 建立基线后本机关掉一个采集站、关掉去广告，云端还是旧值：同步后本机不被还原，云端拿到新值。 */
    @Test fun localChangeSurvivesStaleCloud() = runBlocking {
        sync.syncNow()
        assertEquals(true, app.cms.site(SITE_A)?.enabled)
        app.cms.setEnabled(SITE_A, false)
        app.settings.adStripEnabled = false
        sync.syncNow()
        assertEquals("本机关掉的采集站被云端旧值还原了", false, app.cms.site(SITE_A)?.enabled)
        assertFalse("本机关掉的去广告被云端旧值还原了", app.settings.adStripEnabled)
        val cloud = cloudPortable()
        assertEquals(false, cloudSite(cloud, SITE_A)?.optBoolean("enabled"))
        assertFalse(cloud.getBoolean("adStripEnabled"))
    }

    /** b. 另一台设备改了云端的配置、本机没改：同步后本机采用云端的新值。 */
    @Test fun remoteChangeIsAdopted() = runBlocking {
        sync.syncNow()
        editCloud { portable ->
            cloudSite(portable, SITE_A)?.put("name", REMOTE_NAME)
            portable.put("adStripEnabled", false)
        }
        sync.syncNow()
        assertEquals(REMOTE_NAME, app.cms.site(SITE_A)?.name)
        assertFalse(app.settings.adStripEnabled)
    }

    /** c. 云端带着某个采集站的删除记录：同步后本机删除它，原生段里的旧副本也不会把它加回来。 */
    @Test fun remoteTombstoneDeletesItem() = runBlocking {
        sync.syncNow()
        assertNotNull(app.cms.site(SITE_B))
        val deletedAt = System.currentTimeMillis()
        editCloud { portable ->
            portable.put("cmsSites", JSONArray().put(site(SITE_A)))
            portable.put("configTombstones", JSONObject().put("cmsSites", JSONObject().put(SITE_B, deletedAt)))
        }
        sync.syncNow()
        assertNull("云端删除记录没有生效", app.cms.site(SITE_B))
        val cloud = cloudPortable()
        assertNull(cloudSite(cloud, SITE_B))
        assertEquals(deletedAt, cloud.getJSONObject("configTombstones").getJSONObject("cmsSites").getLong(SITE_B))
    }

    /** d. GET 拿到 ETag 后 PUT 带 If-Match；遇到 412 整轮重来；连续 412 给出中文提示。 */
    @Test fun uploadUsesIfMatchAndRetriesOn412() = runBlocking {
        sync.syncNow()
        assertEquals(listOf("If-Match=\"v1\" -> 204"), dav.putConditions)
        dav.failNextPuts(1)
        sync.syncNow()
        assertEquals(listOf("If-Match=\"v2\" -> 412", "If-Match=\"v2\" -> 204"), dav.putConditions.drop(1))
        assertEquals("412 后应重新 GET", 2, dav.requests.drop(dav.requests.size - 4).count { it.startsWith("GET") })
        dav.failNextPuts(MAX_ROUNDS)
        try {
            sync.syncNow()
            fail("连续 412 应当报错")
        } catch (e: WebDAVSync.SyncException) {
            assertTrue(e.message.orEmpty(), e.message.orEmpty().contains("重试 $MAX_ROUNDS 次"))
        }
    }

    /** 云端还没有文件：上传时带 If-None-Match: *。 */
    @Test fun firstUploadUsesIfNoneMatch() = runBlocking {
        val fresh = MockWebDav(USERNAME, PASSWORD).apply { seedFolder() }
        try {
            sync.serverURL = fresh.start()
            sync.saveConfig()
            assertTrue(sync.syncNow().startsWith("首次上传完成"))
            assertEquals(listOf("If-None-Match=* -> 204"), fresh.putConditions)
            assertNotNull(fresh.cloudFile())
        } finally {
            fresh.shutdown()
        }
    }

    private fun removeTestSites() {
        listOf(SITE_A, SITE_B).forEach { key -> if (app.cms.site(key) != null) app.cms.remove(key) }
    }

    private fun site(key: String): JSONObject = CMSSite(key, key.uppercase(), "http://127.0.0.1:9/$key", origin = "sync-test").toJSON()

    /** 云端初始文件：只有两个采集站和去广告开关的便携段。 */
    private fun cloudArchive(): ByteArray {
        val portable = JSONObject()
            .put("cmsSites", JSONArray().put(site(SITE_A)).put(site(SITE_B)))
            .put("adStripEnabled", true)
        return encode(JSONObject().put("magic", AppBackup.MAGIC_STRING).put("portable", portable))
    }

    /** 模拟另一台设备：解开云端文件、改便携段、重新上传（ETag 随之变化）。 */
    private fun editCloud(change: (JSONObject) -> Unit) {
        val root = decodeCloud()
        change(root.getJSONObject("portable"))
        dav.replaceCloudFile(encode(root))
    }

    private fun decodeCloud(): JSONObject {
        val bytes = requireNotNull(dav.cloudFile()) { "云端没有同步文件" }
        return JSONObject(String(AppBackup.decodeArchive(bytes), Charsets.UTF_8))
    }

    private fun cloudPortable(): JSONObject = decodeCloud().getJSONObject("portable")

    private fun cloudSite(portable: JSONObject, key: String): JSONObject? {
        val sites = portable.optJSONArray("cmsSites") ?: return null
        return (0 until sites.length()).map(sites::getJSONObject).firstOrNull { it.optString("key") == key }
    }

    private fun encode(root: JSONObject): ByteArray = AppBackup.encodeArchive(root.toString().toByteArray(Charsets.UTF_8))
}
