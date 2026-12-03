import Foundation

/// WebDAV 同步流程：以基线做三方合并（规格见 `shared/sync/README.md`「同步流程」）。
extension WebDAVSync {
    static let maxConflictAttempts = 3
    private static let millisecondsPerSecond = 1000.0

    /// 一轮双向同步的计算结果（在后台线程算好，回到主线程执行）。
    struct SyncPlan: Sendable {
        /// 写入合并结果后的云端归档 R'。
        let restoreData: Data
        let removals: SyncRemovals
        let tombstones: SyncTombstones
        /// 恢复完成、上传之前的过渡基线：云端内容 R 加上合并后的删除记录。
        let interimBase: SyncBase
    }

    // MARK: 双向同步

    /// 返回是否合并了云端内容（云端没有文件时为 false）。412 时整轮重来，最多 `maxConflictAttempts` 次。
    func runThreeWaySync(_ target: Target) async throws -> Bool {
        for _ in 0..<Self.maxConflictAttempts {
            do {
                return try await syncRound(target)
            } catch SyncError.preconditionFailed {
                continue
            }
        }
        throw SyncError.conflictRetriesExhausted(Self.maxConflictAttempts)
    }

    private func syncRound(_ target: Target) async throws -> Bool {
        let remote = try await transport.get(target)
        guard let remote, AppBackup.isBackupData(remote.data) else {
            let condition = remote.map(WebDAVPutCondition.replacing) ?? .ifNoneMatch
            let data = try await AppBackup.createBackupData()
            try await upload(data, to: target, condition: condition)
            return false
        }
        let carryover = AppBackup.extractCarryover(from: remote.data)
        let localData = try await AppBackup.createBackupData(preserving: carryover)
        let base = baseStore.load(target: baseTarget(target))
        let nowMs = Self.currentMs()
        let plan = try await Task.detached(priority: .userInitiated) {
            try Self.makePlan(local: localData, remote: remote.data, base: base, nowMs: nowMs)
        }.value
        _ = try await AppBackup.restore(from: plan.restoreData, removing: plan.removals)
        storeBase(plan.interimBase, target: target)
        let merged = try await AppBackup.createBackupData(preserving: carryover, tombstones: plan.tombstones)
        try await upload(merged, to: target, condition: .replacing(remote))
        return true
    }

    nonisolated static func makePlan(local: Data, remote: Data, base: SyncBase?, nowMs: Int64) throws -> SyncPlan {
        let localArchive = try AppBackup.decodeArchive(local)
        let remoteArchive = try AppBackup.decodeArchive(remote)
        let localDoc = SyncArchiveDoc.extract(localArchive)
        let remoteDoc = SyncArchiveDoc.extract(remoteArchive)
        let merged = SyncThreeWay(nowMs: nowMs).merge(local: localDoc, base: base.map { restricted($0, to: localDoc) }, remote: remoteDoc)
        let restored = SyncArchiveDoc.applying(merged, toRemote: remoteArchive, local: localArchive)
        var interim = SyncBase(hashing: remoteDoc)
        interim.tombstones = merged.tombstones
        return SyncPlan(
            restoreData: try AppBackup.encodeArchive(restored),
            removals: SyncRemovals(local: localDoc, merged: merged),
            tombstones: merged.tombstones,
            interimBase: interim
        )
    }

    /// 本机归档里缺少的整个集合（例如超出体积上限没导出）不能当作「本机删光了」，这一轮从基线里去掉它。
    private nonisolated static func restricted(_ base: SyncBase, to local: SyncDoc) -> SyncBase {
        var out = base
        out.collections = base.collections.filter { local.collections[$0.key] != nil }
        return out
    }

    // MARK: 仅上传 / 仅拉取

    /// 仅上传：`M = merge(L, B, L)` 只用来生成本机删除对应的删除记录，然后上传。返回上传的字节。
    func pushLocalSnapshot(_ target: Target) async throws -> Data {
        let localData = try await AppBackup.createBackupData()
        let base = baseStore.load(target: baseTarget(target))
        let nowMs = Self.currentMs()
        let data = try await Task.detached(priority: .userInitiated) {
            var archive = try AppBackup.decodeArchive(localData)
            let local = SyncArchiveDoc.extract(archive)
            let merged = SyncThreeWay(nowMs: nowMs).merge(local: local, base: base.map { Self.restricted($0, to: local) }, remote: local)
            var portable = archive.portable ?? AppBackup.PortableData()
            portable.configTombstones = merged.tombstones.isEmpty ? nil : merged.tombstones
            archive.portable = portable
            return try AppBackup.encodeArchive(archive)
        }.value
        try await upload(data, to: target, condition: .unconditional)
        return data
    }

    /// 仅拉取：保持「云端优先」恢复，恢复后以云端内容写基线。
    func pullRemoteSnapshot(_ target: Target) async throws -> AppBackup.RestoreSummary {
        guard let remote = try await transport.get(target) else { throw SyncError.noRemoteBackup }
        let summary = try await AppBackup.restore(from: remote.data)
        await recordBase(fromArchive: remote.data, target: target)
        return summary
    }

    // MARK: 基线

    private func upload(_ data: Data, to target: Target, condition: WebDAVPutCondition) async throws {
        try await transport.put(target, data: data, condition: condition)
        await recordBase(fromArchive: data, target: target)
    }

    /// 以给定归档的内容写基线。
    private func recordBase(fromArchive data: Data, target: Target) async {
        let base = await Task.detached(priority: .utility) {
            (try? AppBackup.decodeArchive(data)).map { SyncBase(hashing: SyncArchiveDoc.extract($0)) }
        }.value
        storeBase(base, target: target)
    }

    /// 写基线失败（或归档无法解析）时删除旧基线：宁可下次按「没有基线」处理，也不能拿过期基线去比较。
    private func storeBase(_ base: SyncBase?, target: Target) {
        guard let base else {
            baseStore.remove()
            return
        }
        do {
            try baseStore.save(base, target: baseTarget(target))
        } catch {
            baseStore.remove()
        }
    }

    func baseTarget(_ target: Target) -> String {
        SyncBaseStore.target(serverURL: target.baseURL.absoluteString, folder: target.folder, username: username)
    }

    private nonisolated static func currentMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * millisecondsPerSecond).rounded())
    }
}
