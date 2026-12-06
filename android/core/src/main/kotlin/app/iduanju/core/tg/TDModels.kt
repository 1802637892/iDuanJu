package app.iduanju.core.tg

/** The user's own Telegram API credentials (my.telegram.org -> API development tools). Never bundled. */
data class TDCredentials(val apiId: String, val apiHash: String) {
    val apiIdInt: Int? get() = apiId.trim().toIntOrNull()?.takeIf { it > 0 }
    val isValid: Boolean
        get() {
            val id = apiIdInt ?: return false
            val h = apiHash.trim()
            return id > 0 && h.length == 32 && h.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
        }
}

sealed interface TDAuthState {
    data class Unavailable(val reason: String) : TDAuthState
    data object NeedsCredentials : TDAuthState
    data object Idle : TDAuthState
    data object Starting : TDAuthState
    data object WaitPhone : TDAuthState
    data class WaitCode(val hint: String = "") : TDAuthState
    data class WaitPassword(val hint: String = "") : TDAuthState
    data class Ready(val user: String = "") : TDAuthState
    data object LoggingOut : TDAuthState
    data object Closed : TDAuthState
    data class Failed(val message: String) : TDAuthState

    val label: String
        get() = when (this) {
            is Unavailable -> reason
            NeedsCredentials -> "未填写 api_id / api_hash"
            Idle -> "未启动"
            Starting -> "正在启动 / 恢复登录…"
            WaitPhone -> "请输入手机号"
            is WaitCode -> "请输入验证码" + if (hint.isBlank()) "" else "（$hint）"
            is WaitPassword -> "请输入两步验证密码" + if (hint.isBlank()) "" else "（提示：$hint）"
            is Ready -> "已登录" + if (user.isBlank()) "" else " $user"
            LoggingOut -> "正在退出…"
            Closed -> "TDLib 已关闭"
            is Failed -> "出错：$message"
        }

    val isReady: Boolean get() = this is Ready
    val isStarting: Boolean get() = this is Starting
}

data class TDChat(val id: Long, val title: String, val isChannel: Boolean, val unread: Int = 0)

data class TDChannelInfo(
    val chatId: Long,
    val title: String,
    val memberCount: Int = 0,
    val restriction: String = "",
    val hasSensitiveContent: Boolean = false,
)

/** TDLib message ids are server ids << 20 for server-side messages. */
object TDMsgId {
    fun server(td: Long): Int = (td ushr 20).toInt()
    fun td(server: Int): Long = server.toLong() shl 20
}

sealed class TDException(message: String) : Exception(message) {
    class NotLoggedIn : TDException("未登录 TDLib")
    class Restricted(val channel: String, val reason: String) : TDException(
        "@$channel 对当前账号受限" + (if (reason.isEmpty()) "" else "：$reason") +
            "。如果是敏感内容限制：在 TDLib 登录页打开「显示敏感内容」（账号允许时可用），或在 Telegram 官方 App/网页 设置 → 隐私与安全 → 敏感内容 打开后回来刷新。"
    )
    class PrivateChannel(val channel: String) : TDException(
        "@$channel 是私有频道或你没有访问权限（CHANNEL_PRIVATE），需要先用这个账号加入。"
    )
    class NotFound(val channel: String) : TDException("TDLib 找不到 @$channel（用户名不存在或已更改）")
}

/** A Telegram bot deep link (`t.me/<bot>?start=<payload>` or `tg://resolve?domain=<bot>&start=<payload>`). */
data class TGBotLink(val bot: String, val payload: String) {
    val tgUrl: String get() = "tg://resolve?domain=$bot&start=${java.net.URLEncoder.encode(payload, "UTF-8")}"
    val webUrl: String get() = "https://t.me/$bot?start=${java.net.URLEncoder.encode(payload, "UTF-8")}"

    companion object {
        fun parse(raw: String): TGBotLink? {
            val s = raw.trim()
            if (s.isEmpty()) return null
            val uri = runCatching { java.net.URI(s) }.getOrNull() ?: return null
            val query = uri.rawQuery.orEmpty().split('&').mapNotNull { kv ->
                val i = kv.indexOf('=')
                if (i <= 0) null else {
                    val k = kv.substring(0, i).lowercase()
                    val v = runCatching { java.net.URLDecoder.decode(kv.substring(i + 1), "UTF-8") }.getOrElse { kv.substring(i + 1) }
                    k to v
                }
            }.toMap()
            val payload = query["start"]?.takeIf { it.isNotEmpty() } ?: return null
            val scheme = uri.scheme?.lowercase().orEmpty()
            val host = uri.host?.lowercase().orEmpty()
            val bot = when {
                scheme == "tg" && host == "resolve" -> query["domain"]
                host in setOf("t.me", "www.t.me", "telegram.me", "www.telegram.me", "telegram.dog") ->
                    uri.path.orEmpty().trim('/').substringBefore('/')
                else -> null
            }?.takeIf { it.length in 3..64 && it.all { c -> c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '_' } }
                ?: return null
            return TGBotLink(bot, payload)
        }
    }
}

/** Engine contract matching iOS `TDEngine` (implemented by `TDLibJniEngine` when TDLib AAR is linked). */
interface TDEngine : TDFileStreamSource {
    var onState: ((TDAuthState) -> Unit)?
    suspend fun start(credentials: TDCredentials, dir: java.io.File, dbKey: String)
    suspend fun sendPhone(phone: String)
    suspend fun sendCode(code: String)
    suspend fun sendPassword(password: String)
    suspend fun logOut()
    suspend fun chats(limit: Int = 200): List<TDChat>
    suspend fun resolve(username: String): TDChannelInfo
    suspend fun history(chatId: Long, channel: String, fromMessageId: Long = 0L, limit: Int = 30): List<TGPost>
    suspend fun search(chatId: Long, channel: String, query: String, fromMessageId: Long = 0L, limit: Int = 30): List<TGPost>
    suspend fun startBot(username: String, payload: String, timeoutMs: Long = 20_000L): List<TGPost>
    suspend fun download(fileId: Int): java.io.File
    suspend fun sensitiveContent(): Pair<Boolean, Boolean>
    suspend fun setSensitiveContent(enabled: Boolean)
}
