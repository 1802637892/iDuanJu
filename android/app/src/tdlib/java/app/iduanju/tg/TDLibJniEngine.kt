package app.iduanju.tg

import android.os.Build
import app.iduanju.BuildConfig
import app.iduanju.core.tg.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.drinkless.tdlib.Client
import org.drinkless.tdlib.TdApi
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * TDLib JNI engine backed by prebuilt `io.github.tdlib-android:core` (official TDLib 1.8.71, BSL-1.0).
 * Mirrors iOS `TDLibKitEngine.swift` 1:1. Runs only with the user's own `api_id` / `api_hash`.
 */
class TDLibJniEngine : TDEngine {
    override var onState: ((TDAuthState) -> Unit)? = null

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile private var client: Client? = null
    @Volatile private var params: Triple<TDCredentials, File, String>? = null
    private val botCollectors = ConcurrentHashMap<Long, (TdApi.Message) -> Unit>()

    class TDCallException(val code: Int, val tdMessage: String) : Exception("$code $tdMessage")

    override suspend fun start(credentials: TDCredentials, dir: File, dbKey: String) {
        params = Triple(credentials, dir, dbKey)
        runCatching { Client.execute(TdApi.SetLogVerbosityLevel(1)) }
        val cl = Client.create(
            { obj -> handleUpdate(obj) },
            { err -> android.util.Log.w("IDJ-TD", "update handler error", err) },
            { err -> android.util.Log.w("IDJ-TD", "default handler error", err) },
        )
        client = cl
        // Kick TDLib to emit AuthorizationStateWaitTdlibParameters if not already sent.
        runCatching { send(TdApi.GetAuthorizationState()) }
    }

    private fun handleUpdate(obj: TdApi.Object) {
        when (obj) {
            is TdApi.UpdateAuthorizationState -> handleAuth(obj.authorizationState)
            is TdApi.UpdateNewMessage -> {
                val msg = obj.message ?: return
                if (!msg.isOutgoing) {
                    botCollectors[msg.chatId]?.invoke(msg)
                }
            }
        }
    }

    private fun handleAuth(state: TdApi.AuthorizationState?) {
        when (state) {
            is TdApi.AuthorizationStateWaitTdlibParameters -> {
                val (c, dir, key) = params ?: return
                val apiId = c.apiIdInt ?: return
                scope.launch {
                    try {
                        send(
                            TdApi.SetTdlibParameters(
                                /* useTestDc = */ false,
                                /* databaseDirectory = */ File(dir, "db").absolutePath,
                                /* filesDirectory = */ File(dir, "files").absolutePath,
                                /* databaseEncryptionKey = */ key.toByteArray(Charsets.UTF_8),
                                /* useFileDatabase = */ true,
                                /* useChatInfoDatabase = */ true,
                                /* useMessageDatabase = */ true,
                                /* useSecretChats = */ false,
                                /* apiId = */ apiId,
                                /* apiHash = */ c.apiHash.trim(),
                                /* systemLanguageCode = */ "zh-hans",
                                /* deviceModel = */ Build.MODEL.orEmpty().ifBlank { "Android" },
                                /* systemVersion = */ "Android ${Build.VERSION.RELEASE.orEmpty()}",
                                /* applicationVersion = */ BuildConfig.VERSION_NAME,
                            ),
                        )
                    } catch (t: Throwable) {
                        val m = t.message ?: t.javaClass.simpleName
                        if (m.contains("encryption", true) || m.contains("wrong", true)) {
                            onState?.invoke(TDAuthState.Failed("本地会话数据库无法用当前密钥打开（$m）。请点「重置本地会话」后重新登录。"))
                        } else {
                            onState?.invoke(TDAuthState.Failed(m))
                        }
                    }
                }
            }
            is TdApi.AuthorizationStateWaitPhoneNumber -> onState?.invoke(TDAuthState.WaitPhone)
            is TdApi.AuthorizationStateWaitCode -> {
                val phone = state.codeInfo?.phoneNumber.orEmpty()
                onState?.invoke(TDAuthState.WaitCode(if (phone.isNotEmpty()) "已发送到 $phone" else ""))
            }
            is TdApi.AuthorizationStateWaitPassword -> onState?.invoke(TDAuthState.WaitPassword(state.passwordHint.orEmpty()))
            is TdApi.AuthorizationStateReady -> {
                scope.launch {
                    val user = runCatching { send(TdApi.GetMe()) }.getOrNull()
                    val name = listOfNotNull(user?.firstName, user?.lastName).joinToString(" ").trim()
                    onState?.invoke(TDAuthState.Ready(name))
                }
            }
            is TdApi.AuthorizationStateLoggingOut, is TdApi.AuthorizationStateClosing -> onState?.invoke(TDAuthState.LoggingOut)
            is TdApi.AuthorizationStateClosed -> {
                client = null
                onState?.invoke(TDAuthState.Closed)
            }
            else -> onState?.invoke(TDAuthState.Failed("需要在官方客户端完成的登录步骤（邮箱/注册等）"))
        }
    }

    private suspend fun <R : TdApi.Object> send(fn: TdApi.Function<R>): R {
        val cl = client ?: throw IllegalStateException("TDLib 未启动")
        return suspendCancellableCoroutine { cont ->
            cl.send(fn) { result ->
                if (!cont.isActive) return@send
                when (result) {
                    is TdApi.Error -> cont.resumeWithException(TDCallException(result.code, result.message.orEmpty()))
                    else -> {
                        @Suppress("UNCHECKED_CAST")
                        cont.resume(result as R)
                    }
                }
            }
        }
    }

    override suspend fun sendPhone(phone: String) {
        send(TdApi.SetAuthenticationPhoneNumber(phone, null))
    }

    override suspend fun sendCode(code: String) {
        send(TdApi.CheckAuthenticationCode(code))
    }

    override suspend fun sendPassword(password: String) {
        send(TdApi.CheckAuthenticationPassword(password))
    }

    override suspend fun logOut() {
        send(TdApi.LogOut())
    }

    override suspend fun chats(limit: Int): List<TDChat> {
        runCatching { send(TdApi.LoadChats(TdApi.ChatListMain(), limit)) }
        val ids = send(TdApi.GetChats(TdApi.ChatListMain(), limit)).chatIds ?: LongArray(0)
        val out = ArrayList<TDChat>(ids.size)
        for (id in ids) {
            val chat = runCatching { send(TdApi.GetChat(id)) }.getOrNull() ?: continue
            val isChannel = when (val t = chat.type) {
                is TdApi.ChatTypeSupergroup -> t.isChannel
                is TdApi.ChatTypeBasicGroup -> false
                else -> continue
            }
            out.add(TDChat(id = chat.id, title = chat.title.orEmpty(), isChannel = isChannel, unread = chat.unreadCount))
        }
        return out
    }

    override suspend fun resolve(username: String): TDChannelInfo {
        val chat = try {
            send(TdApi.SearchPublicChat(username))
        } catch (t: Throwable) {
            val m = t.message.orEmpty()
            when {
                "CHANNEL_PRIVATE" in m -> throw TDException.PrivateChannel(username)
                "USERNAME_NOT_OCCUPIED" in m || "USERNAME_INVALID" in m || m.startsWith("400 ") -> throw TDException.NotFound(username)
                else -> throw t
            }
        }
        var memberCount = 0
        var restriction = ""
        var sensitive = false
        val t = chat.type
        if (t is TdApi.ChatTypeSupergroup) {
            runCatching { send(TdApi.GetSupergroup(t.supergroupId)) }.getOrNull()?.let { sg ->
                memberCount = sg.memberCount
                restriction = sg.restrictionInfo?.restrictionReason.orEmpty()
                sensitive = sg.restrictionInfo?.hasSensitiveContent == true
            }
        }
        runCatching { send(TdApi.OpenChat(chat.id)) }
        return TDChannelInfo(
            chatId = chat.id,
            title = chat.title.orEmpty(),
            memberCount = memberCount,
            restriction = restriction,
            hasSensitiveContent = sensitive,
        )
    }

    override suspend fun history(chatId: Long, channel: String, fromMessageId: Long, limit: Int): List<TGPost> {
        var r = send(TdApi.GetChatHistory(chatId, fromMessageId, 0, limit, false))
        if ((r.messages?.size ?: 0) < 5) {
            val again = runCatching { send(TdApi.GetChatHistory(chatId, fromMessageId, 0, limit, false)) }.getOrNull()
            if (again != null && (again.messages?.size ?: 0) > (r.messages?.size ?: 0)) r = again
        }
        return messagesToPosts(r.messages?.toList().orEmpty(), channel)
    }

    override suspend fun search(chatId: Long, channel: String, query: String, fromMessageId: Long, limit: Int): List<TGPost> {
        val r = send(TdApi.SearchChatMessages(chatId, null, query, null, fromMessageId, 0, limit, TdApi.SearchMessagesFilterEmpty()))
        return messagesToPosts(r.messages?.toList().orEmpty(), channel)
    }

    override suspend fun startBot(username: String, payload: String, timeoutMs: Long): List<TGPost> {
        val chat = send(TdApi.SearchPublicChat(username))
        val priv = chat.type as? TdApi.ChatTypePrivate ?: throw IllegalArgumentException("@$username 不是机器人")
        val collected = CopyOnWriteArrayList<TdApi.Message>()
        botCollectors[chat.id] = { m -> collected.add(m) }
        try {
            send(TdApi.SendBotStartMessage(priv.userId, chat.id, payload))
            val startAt = System.currentTimeMillis()
            var lastCount = 0
            var quietSince = startAt
            while (System.currentTimeMillis() - startAt < timeoutMs) {
                delay(500)
                val n = collected.size
                if (n != lastCount) {
                    lastCount = n
                    quietSince = System.currentTimeMillis()
                }
                if (n > 0 && System.currentTimeMillis() - quietSince > 3_000L) break
            }
            return messagesToPosts(collected.toList(), username)
        } finally {
            botCollectors.remove(chat.id)
        }
    }

    override suspend fun download(fileId: Int): File {
        repeat(4) {
            val f = send(TdApi.DownloadFile(fileId, 16, 0L, 0L, true))
            val local = f.local
            if (local != null && local.isDownloadingCompleted && !local.path.isNullOrEmpty()) {
                return File(local.path)
            }
        }
        throw IllegalStateException("TDLib 文件下载未完成")
    }

    override suspend fun fileState(fileId: Int): TDFileState {
        val f = send(TdApi.GetFile(fileId))
        return TDFileState(
            size = f.size,
            expectedSize = f.expectedSize,
            completed = f.local?.isDownloadingCompleted == true,
            path = f.local?.path.orEmpty(),
        )
    }

    override suspend fun requestDownload(fileId: Int, offset: Long, limit: Long, priority: Int) {
        send(TdApi.DownloadFile(fileId, priority, offset, limit, false))
    }

    override suspend fun downloadedPrefix(fileId: Int, offset: Long): Long {
        return send(TdApi.GetFileDownloadedPrefixSize(fileId, offset)).size
    }

    override suspend fun readPart(fileId: Int, offset: Long, count: Int): ByteArray {
        return send(TdApi.ReadFilePart(fileId, offset, count.toLong())).data ?: ByteArray(0)
    }

    override suspend fun cancelDownload(fileId: Int) {
        runCatching { send(TdApi.CancelDownloadFile(fileId, false)) }
    }

    override suspend fun sensitiveContent(): Pair<Boolean, Boolean> {
        suspend fun boolOpt(name: String): Boolean {
            val v = runCatching { send(TdApi.GetOption(name)) }.getOrNull()
            return (v as? TdApi.OptionValueBoolean)?.value == true
        }
        return boolOpt("can_ignore_sensitive_content_restrictions") to boolOpt("ignore_sensitive_content_restrictions")
    }

    override suspend fun setSensitiveContent(enabled: Boolean) {
        send(TdApi.SetOption("ignore_sensitive_content_restrictions", TdApi.OptionValueBoolean(enabled)))
    }

    companion object {
        fun messagesToPosts(messages: List<TdApi.Message>, channel: String): List<TGPost> {
            val out = ArrayList<TGPost>()
            val albumIndex = HashMap<Long, Int>()
            for (m in messages.sortedByDescending { it.id }) {
                val serverId = if (m.id % (1L shl 20) == 0L) TDMsgId.server(m.id) else m.id.toInt()
                val p = TGPost(channel = channel, msgId = serverId, date = m.date.toLong())
                p.author = m.authorSignature.orEmpty()
                val views = m.interactionInfo?.viewCount ?: 0
                if (views > 0) {
                    p.views = if (views >= 1000) String.format(java.util.Locale.US, "%.1fK", views / 1000.0) else views.toString()
                }
                val link = "https://t.me/$channel/$serverId"
                var caption: TdApi.FormattedText? = null
                when (val content = m.content) {
                    is TdApi.MessageText -> {
                        caption = content.text
                        content.linkPreview?.let { lp ->
                            p.preview = TGLinkPreview(
                                site = lp.siteName.orEmpty(),
                                title = lp.title.orEmpty(),
                                desc = lp.description?.text.orEmpty(),
                                image = "",
                                url = lp.url.orEmpty(),
                            )
                        }
                    }
                    is TdApi.MessagePhoto -> {
                        caption = content.caption
                        val sizes = content.photo?.sizes?.toList().orEmpty()
                        val best = sizes.lastOrNull { it.width <= 1280 } ?: sizes.lastOrNull()
                        if (best?.photo != null) {
                            p.media = listOf(
                                TGMedia(
                                    kind = TGMedia.Kind.photo,
                                    thumb = "${TDFileRef.SCHEME}://${best.photo.id}",
                                    link = link,
                                    spoiler = content.hasSpoiler,
                                ),
                            )
                        }
                    }
                    is TdApi.MessageVideo -> {
                        caption = content.caption
                        val v = content.video
                        if (v?.video != null) {
                            val thumb = v.thumbnail?.file?.id?.let { "${TDFileRef.SCHEME}://$it" }.orEmpty()
                            val size = if (v.video.size > 0L) v.video.size else v.video.expectedSize
                            val ref = TDFileRef(
                                id = v.video.id,
                                mime = v.mimeType.orEmpty().ifBlank { "video/mp4" },
                                streaming = v.supportsStreaming,
                                size = size,
                            )
                            p.media = listOf(
                                TGMedia(
                                    kind = TGMedia.Kind.video,
                                    thumb = thumb,
                                    video = ref.toUriString(),
                                    duration = v.duration,
                                    link = link,
                                    spoiler = content.hasSpoiler,
                                ),
                            )
                        }
                    }
                    is TdApi.MessageAnimation -> {
                        caption = content.caption
                        val a = content.animation
                        if (a?.animation != null) {
                            val thumb = a.thumbnail?.file?.id?.let { "${TDFileRef.SCHEME}://$it" }.orEmpty()
                            val ref = TDFileRef(
                                id = a.animation.id,
                                mime = a.mimeType.orEmpty().ifBlank { "video/mp4" },
                                streaming = true,
                                size = if (a.animation.size > 0L) a.animation.size else a.animation.expectedSize,
                            )
                            p.media = listOf(
                                TGMedia(
                                    kind = TGMedia.Kind.gif,
                                    thumb = thumb,
                                    video = ref.toUriString(),
                                    duration = a.duration,
                                    link = link,
                                    spoiler = content.hasSpoiler,
                                ),
                            )
                        }
                    }
                    is TdApi.MessageDocument -> {
                        caption = content.caption
                        val name = content.document?.fileName.orEmpty()
                        p.text = if (name.isNotEmpty()) "📎 $name" else "📎 文件"
                    }
                    else -> {
                        p.text = "[暂不支持的消息类型，可在 Telegram 中查看]"
                    }
                }
                if (caption != null) {
                    val txt = caption.text.orEmpty()
                    if (txt.isNotEmpty()) {
                        p.text = if (p.text.isEmpty()) txt else "${p.text}\n$txt"
                    }
                    p.links = extractUrls(caption)
                }
                val markup = m.replyMarkup
                if (markup is TdApi.ReplyMarkupInlineKeyboard) {
                    val buttons = ArrayList<TGButton>()
                    for (row in markup.rows.orEmpty()) {
                        for (b in row.orEmpty()) {
                            val u = (b.type as? TdApi.InlineKeyboardButtonTypeUrl)?.url
                            if (!u.isNullOrEmpty()) buttons.add(TGButton(b.text.orEmpty(), u))
                        }
                    }
                    p.buttons = buttons
                }

                if (m.mediaAlbumId != 0L) {
                    val existingIdx = albumIndex[m.mediaAlbumId]
                    if (existingIdx != null) {
                        val target = out[existingIdx]
                        target.media = p.media + target.media
                        if (target.text.isEmpty()) target.text = p.text
                        target.links = target.links + p.links
                        target.buttons = target.buttons + p.buttons
                        continue
                    }
                    albumIndex[m.mediaAlbumId] = out.size
                }
                out.add(p)
            }
            return out
        }

        private fun extractUrls(ft: TdApi.FormattedText): List<String> {
            val text = ft.text.orEmpty()
            val entities = ft.entities ?: return emptyList()
            val out = ArrayList<String>()
            for (e in entities) {
                when (val t = e.type) {
                    is TdApi.TextEntityTypeTextUrl -> if (!t.url.isNullOrEmpty()) out.add(t.url)
                    is TdApi.TextEntityTypeUrl -> {
                        val start = e.offset
                        val end = e.offset + e.length
                        if (start >= 0 && end <= text.length && start < end) {
                            val raw = text.substring(start, end)
                            out.add(if (raw.startsWith("http", ignoreCase = true)) raw else "https://$raw")
                        }
                    }
                }
            }
            return out
        }
    }
}
