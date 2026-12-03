import Foundation

/// 云端同步文件及其强 ETag（弱 ETag 或服务器未返回时为 nil）。
struct WebDAVRemoteFile: Sendable {
    let data: Data
    let etag: String?
}

/// PUT 的前置条件：覆盖时带 `If-Match`，云端没有文件时带 `If-None-Match: *`。
enum WebDAVPutCondition: Sendable, Equatable {
    case unconditional
    case ifMatch(String)
    case ifNoneMatch

    var headers: [String: String] {
        switch self {
        case .unconditional: return [:]
        case .ifMatch(let etag): return ["If-Match": etag]
        case .ifNoneMatch: return ["If-None-Match": "*"]
        }
    }

    /// 覆盖 GET 到的文件时使用的条件；没有强 ETag 时只能无条件覆盖。
    static func replacing(_ file: WebDAVRemoteFile) -> WebDAVPutCondition {
        file.etag.map(WebDAVPutCondition.ifMatch) ?? .unconditional
    }
}

/// WebDAV 传输层，测试中可替换为内存实现。PUT 遇到 HTTP 412 时抛出 `WebDAVSync.SyncError.preconditionFailed`。
protocol WebDAVTransport: Sendable {
    func ensureFolder(_ target: WebDAVSync.Target) async throws -> Int
    func get(_ target: WebDAVSync.Target) async throws -> WebDAVRemoteFile?
    func put(_ target: WebDAVSync.Target, data: Data, condition: WebDAVPutCondition) async throws
}

struct LiveWebDAVTransport: WebDAVTransport {
    func ensureFolder(_ target: WebDAVSync.Target) async throws -> Int {
        try await WebDAVSync.probeAndEnsureFolder(target)
    }

    func get(_ target: WebDAVSync.Target) async throws -> WebDAVRemoteFile? {
        try await WebDAVSync.getFile(target)
    }

    func put(_ target: WebDAVSync.Target, data: Data, condition: WebDAVPutCondition) async throws {
        try await WebDAVSync.putFile(target, data: data, headers: condition.headers)
    }
}
