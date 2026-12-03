package app.iduanju.tv.support

import android.util.Base64
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONObject

/**
 * 测试进程内模拟的 WebDAV 服务器（开发说明 §6）：PROPFIND(Depth 0) / MKCOL / GET / PUT，
 * 校验 Basic 认证，`sync.idjbackup` 存在内存里；云端初始文件由 [seed] 写入。
 * GET 返回强 ETag，PUT 校验 If-Match / If-None-Match（不符返回 412）；[failNextPuts] 模拟另一台设备抢先上传。
 */
class MockWebDav(username: String, password: String) {
    val server = MockWebServer()
    private val auth = "Basic " + Base64.encodeToString("$username:$password".toByteArray(), Base64.NO_WRAP)
    private val files = HashMap<String, ByteArray>()
    private val versions = HashMap<String, Int>()
    private val collections = HashSet<String>()
    private var pendingConflicts = 0
    val requests = ArrayList<String>()
    /** 每次 PUT 的条件头，格式 `If-Match=<etag>` / `If-None-Match=*` / `none`，以及响应码。 */
    val putConditions = ArrayList<String>()

    /** 启动并返回根地址（带 /dav/ 路径）。 */
    fun start(): String {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = synchronized(this@MockWebDav) { respond(request) }
        }
        server.start()
        return server.url("/dav/").toString()
    }

    private fun respond(request: RecordedRequest): MockResponse {
        val path = request.path.orEmpty().substringBefore('?')
        requests += "${request.method} $path"
        if (request.getHeader("Authorization") != auth) return MockResponse().setResponseCode(401)
        val body = request.body.readByteArray()
        return when (request.method) {
            "PROPFIND" -> if (path.trimEnd('/') in collections || path in files) MockResponse().setResponseCode(207) else MockResponse().setResponseCode(404)
            "MKCOL" -> { collections += path.trimEnd('/'); MockResponse().setResponseCode(201) }
            "GET" -> files[path]?.let { MockResponse().setResponseCode(200).setHeader("ETag", etagOf(path)).setBody(okio.Buffer().write(it)) }
                ?: MockResponse().setResponseCode(404)
            "PUT" -> put(path, body, request)
            else -> MockResponse().setResponseCode(405)
        }
    }

    private fun put(path: String, body: ByteArray, request: RecordedRequest): MockResponse {
        val ifMatch = request.getHeader("If-Match")
        val ifNoneMatch = request.getHeader("If-None-Match")
        val condition = when {
            ifMatch != null -> "If-Match=$ifMatch"
            ifNoneMatch != null -> "If-None-Match=$ifNoneMatch"
            else -> "none"
        }
        val isConflict = pendingConflicts > 0 ||
            (ifMatch != null && (path !in files || ifMatch != etagOf(path))) ||
            (ifNoneMatch == "*" && path in files)
        if (pendingConflicts > 0) pendingConflicts--
        putConditions += "$condition -> ${if (isConflict) PRECONDITION_FAILED else NO_CONTENT}"
        if (isConflict) return MockResponse().setResponseCode(PRECONDITION_FAILED)
        store(path, body)
        return MockResponse().setResponseCode(NO_CONTENT)
    }

    private fun store(path: String, body: ByteArray) {
        files[path] = body
        versions[path] = (versions[path] ?: 0) + 1
    }

    private fun etagOf(path: String): String = "\"v${versions[path] ?: 0}\""

    /** 云端初始文件：一份带有「另一台设备」进度的快照（复刻原型里 iPhone 那条进度）。 */
    @Synchronized
    fun seed(body: ByteArray) {
        seedFolder()
        store(CLOUD_PATH, body)
    }

    /** 只建目录、不放同步文件（云端尚无文件）。 */
    @Synchronized
    fun seedFolder() {
        collections += "/dav"
        collections += "/dav/iDuanJu"
    }

    /** 另一台设备上传了新文件：内容替换，ETag 随之变化。 */
    @Synchronized
    fun replaceCloudFile(body: ByteArray) = store(CLOUD_PATH, body)

    /** 接下来 [count] 次 PUT 一律返回 412，模拟同步期间被其他设备抢先改了云端文件。 */
    @Synchronized
    fun failNextPuts(count: Int) {
        pendingConflicts = count
    }

    /** 云端当前的同步文件（没有则 null）。 */
    @Synchronized
    fun cloudFile(): ByteArray? = files[CLOUD_PATH]

    fun shutdown() = server.shutdown()

    companion object {
        const val CLOUD_PATH = "/dav/iDuanJu/sync.idjbackup"
        private const val PRECONDITION_FAILED = 412
        private const val NO_CONTENT = 204

        /** 便携 JSON 里一条观看进度（与 AppBackup.buildPortable 的 progress 项一致）。 */
        fun progressJson(sid: String, title: String, episode: Int, seconds: Double, duration: Double, updatedAt: Long): JSONObject = JSONObject()
            .put("sid", sid).put("title", title).put("cover", "").put("epIndex", episode - 1).put("ep", episode)
            .put("sec", seconds).put("dur", duration).put("updatedAtMs", updatedAt).put("epTitle", "").put("epGroup", "")
    }
}
