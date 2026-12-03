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
 */
class MockWebDav(username: String, password: String) {
    val server = MockWebServer()
    private val auth = "Basic " + Base64.encodeToString("$username:$password".toByteArray(), Base64.NO_WRAP)
    private val files = HashMap<String, ByteArray>()
    private val collections = HashSet<String>()
    val requests = ArrayList<String>()

    /** 启动并返回根地址（带 /dav/ 路径）。 */
    fun start(): String {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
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
            "GET" -> files[path]?.let { MockResponse().setResponseCode(200).setBody(okio.Buffer().write(it)) } ?: MockResponse().setResponseCode(404)
            "PUT" -> { files[path] = body; MockResponse().setResponseCode(204) }
            else -> MockResponse().setResponseCode(405)
        }
    }

    /** 云端初始文件：一份带有「另一台设备」进度的快照（复刻原型里 iPhone 那条进度）。 */
    fun seed(body: ByteArray) {
        collections += "/dav"
        collections += "/dav/iDuanJu"
        files[CLOUD_PATH] = body
    }

    /** 云端当前的同步文件（没有则 null）。 */
    fun cloudFile(): ByteArray? = files[CLOUD_PATH]

    fun shutdown() = server.shutdown()

    companion object {
        const val CLOUD_PATH = "/dav/iDuanJu/sync.idjbackup"

        /** 便携 JSON 里一条观看进度（与 AppBackup.buildPortable 的 progress 项一致）。 */
        fun progressJson(sid: String, title: String, episode: Int, seconds: Double, duration: Double, updatedAt: Long): JSONObject = JSONObject()
            .put("sid", sid).put("title", title).put("cover", "").put("epIndex", episode - 1).put("ep", episode)
            .put("sec", seconds).put("dur", duration).put("updatedAtMs", updatedAt).put("epTitle", "").put("epGroup", "")
    }
}
