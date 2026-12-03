package app.iduanju.data

import android.content.Context
import app.iduanju.core.sync.SyncBaseline
import app.iduanju.core.sync.SyncDocument
import app.iduanju.core.sync.ThreeWayMerger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File

/** 云端同步文件及其强 ETag（弱 ETag 不能用于 If-Match，记为 null）。 */
internal class RemoteSnapshot(val bytes: ByteArray, val etag: String?)

/** 上传时的前置条件。 */
internal sealed interface UploadPrecondition {
    /** 无条件覆盖（仅上传，或服务器没给 ETag）。 */
    data object None : UploadPrecondition
    data class IfMatch(val etag: String) : UploadPrecondition
    /** 云端原本没有文件：If-None-Match: *。 */
    data object IfAbsent : UploadPrecondition
}

/** WebDAV 读写；put 遇到 412 返回 false。 */
internal interface SyncTransport {
    fun get(): RemoteSnapshot?
    fun put(data: ByteArray, precondition: UploadPrecondition): Boolean
}

/** 本地基线 `filesDir/sync-base.json`：不上传；目标不一致或读不出来时视为没有基线。 */
internal class SyncBaseStore(private val file: File) {
    fun load(target: String): SyncDocument? =
        runCatching { file.takeIf { it.isFile }?.readText()?.let { SyncBaseline.decode(it, target) } }.getOrNull()

    fun save(doc: SyncDocument, target: String) {
        val tmp = File(file.path + ".tmp")
        tmp.writeText(SyncBaseline.encode(SyncBaseline.hash(doc), target))
        if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
    }

    fun clear() {
        file.delete()
    }

    companion object {
        const val FILE_NAME = "sync-base.json"
    }
}

/** 双向同步一轮的结果。 */
internal data class SyncOutcome(val hasMergedRemote: Boolean, val books: Int, val pulled: List<WatchProgress>)

/**
 * WebDAV 同步流程（规格 shared/sync/README.md「同步流程」）：
 * GET 记下 ETag → L 本机导出、B 基线、R 云端 → M = merge(L, B, R) → 把 M 写回 R 得到 R'、本机删掉 M 里没有的 →
 * restore(R') → 导出并带 If-Match 上传（412 整轮重来，最多 [MAX_ROUNDS] 次）→ 以上传内容写基线。
 */
internal class ConfigSyncFlow(
    private val ctx: Context,
    private val transport: SyncTransport,
    private val baseStore: SyncBaseStore,
    private val target: String,
) {
    private val merger = ThreeWayMerger()

    suspend fun syncNow(): SyncOutcome {
        repeat(MAX_ROUNDS) { syncRound()?.let { return it } }
        throw WebDAVSync.SyncException(CONFLICT_MESSAGE)
    }

    /** 仅上传：M = merge(L, B, L)，只为生成本机删除对应的删除记录；无条件覆盖云端。返回上传字节数。 */
    suspend fun pushOnly(): Int {
        val root = AppBackup.createBackupJson(ctx)
        val local = extract(root)
        val merged = merge(local, loadBase(), local)
        return upload(root, merged.tombstones, UploadPrecondition.None) ?: throw WebDAVSync.SyncException(PUSH_REJECTED_MESSAGE)
    }

    /** 仅拉取：保持「云端优先」（相当于没有基线的合并，云端删除记录照样生效），恢复后以云端内容写基线。 */
    suspend fun pullOnly(): AppBackup.RestoreSummary {
        val remote = withContext(Dispatchers.IO) { transport.get() } ?: throw WebDAVSync.SyncException(NO_REMOTE_MESSAGE)
        val remoteRoot = withContext(Dispatchers.IO) { AppBackup.parseArchive(remote.bytes) }
        val remoteDoc = extract(remoteRoot)
        val local = extract(AppBackup.createBackupJson(ctx))
        val summary = restoreMerged(remoteRoot, local, merge(local, null, remoteDoc))
        saveBaseOrClear(remoteDoc)
        return summary
    }

    private suspend fun syncRound(): SyncOutcome? {
        val remote = withContext(Dispatchers.IO) { transport.get() }
        if (remote == null || !AppBackup.isBackupData(remote.bytes)) return uploadInitial(remote)
        val remoteRoot = withContext(Dispatchers.IO) { AppBackup.parseArchive(remote.bytes) }
        val carryover = withContext(Dispatchers.IO) { AppBackup.extractCarryover(remote.bytes) }
        val remoteDoc = extract(remoteRoot)
        val local = extract(AppBackup.createBackupJson(ctx))
        val merged = merge(local, loadBase(), remoteDoc)
        val summary = restoreMerged(remoteRoot, local, merged)
        // 恢复已完成但尚未上传：先写入过渡基线（云端内容 R + 合并后的删除记录），
        // 防止 PUT 412 重试或网络超时后下次同步把 R 的改动误判为本机改动。
        saveBaseOrClear(remoteDoc.copy(tombstones = merged.tombstones))
        val precondition = remote.etag?.let { UploadPrecondition.IfMatch(it) } ?: UploadPrecondition.None
        upload(AppBackup.createBackupJson(ctx, carryover), merged.tombstones, precondition) ?: return null
        return SyncOutcome(hasMergedRemote = true, books = summary.books, pulled = summary.pulled)
    }

    /** 云端没有（或不是同步文件）：上传本机，带上基线里的删除记录。 */
    private suspend fun uploadInitial(remote: RemoteSnapshot?): SyncOutcome? {
        val root = AppBackup.createBackupJson(ctx)
        val local = extract(root)
        val merged = merge(local, loadBase(), local)
        val precondition = when {
            remote == null -> UploadPrecondition.IfAbsent
            remote.etag != null -> UploadPrecondition.IfMatch(remote.etag)
            else -> UploadPrecondition.None
        }
        upload(root, merged.tombstones, precondition) ?: return null
        return SyncOutcome(hasMergedRemote = false, books = 0, pulled = emptyList())
    }

    private suspend fun restoreMerged(remoteRoot: JSONObject, local: SyncDocument, merged: SyncDocument): AppBackup.RestoreSummary {
        withContext(Dispatchers.IO) { ConfigDocWriter.apply(remoteRoot, merged) }
        ConfigLocalApplier.apply(ctx, local, merged)
        return AppBackup.restore(ctx, remoteRoot)
    }

    /** 写入删除记录（去掉上传内容里仍存在的条目）后上传；成功则以上传内容写基线并返回字节数，412 返回 null。 */
    private suspend fun upload(root: JSONObject, tombstones: Map<String, Map<String, Long>>, precondition: UploadPrecondition): Int? {
        val doc = extract(root)
        val kept = tombstones.mapValues { (name, entries) -> entries.filterKeys { doc.item(name, it) == null } }.filterValues { it.isNotEmpty() }
        ConfigDocWriter.putTombstones(root, kept)
        val bytes = withContext(Dispatchers.IO) { AppBackup.encodeArchive(root.toString().toByteArray(Charsets.UTF_8)) }
        if (!withContext(Dispatchers.IO) { transport.put(bytes, precondition) }) return null
        saveBaseOrClear(doc.copy(tombstones = kept))
        return bytes.size
    }

    /** 写基线失败时清掉旧基线，避免下次拿过期基线比较。 */
    private suspend fun saveBaseOrClear(doc: SyncDocument) {
        withContext(Dispatchers.IO) {
            runCatching { baseStore.save(doc, target) }.onFailure { baseStore.clear() }
        }
    }

    private suspend fun extract(root: JSONObject): SyncDocument = withContext(Dispatchers.IO) { ConfigDocExtractor.extract(root) }

    private suspend fun loadBase(): SyncDocument? = withContext(Dispatchers.IO) { baseStore.load(target) }

    /** 合并要给本机的每个值算哈希，放到 IO 线程。 */
    private suspend fun merge(local: SyncDocument, base: SyncDocument?, remote: SyncDocument): SyncDocument =
        withContext(Dispatchers.IO) { merger.merge(local, base, remote, System.currentTimeMillis()) }

    companion object {
        const val MAX_ROUNDS = 3
        const val CONFLICT_MESSAGE = "同步期间云端文件被其他设备修改，已重试 $MAX_ROUNDS 次仍未成功，请稍后再试"
        const val PUSH_REJECTED_MESSAGE = "云端拒绝了上传（HTTP 412），请稍后再试"
        const val NO_REMOTE_MESSAGE = "云端尚无同步文件，请先点击「立即双向同步」或「仅上传」"
    }
}
