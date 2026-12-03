import Foundation
import CryptoKit

/// 三方合并使用的 JSON 值。比较与哈希一律走规范化 JSON（对象键按 UTF-8 字节排序、不含空白），
/// 见 `shared/sync/README.md`。
enum SyncValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([SyncValue])
    case object([String: SyncValue])

    /// 整数化输出的上限：超过它的浮点数保留原样输出，避免 Int64 转换溢出。
    private static let integralDoubleLimit = 1e15
    private static let firstPrintableScalar: UInt32 = 0x20

    // MARK: Foundation 互转

    /// 由 `JSONSerialization` / plist 的对象构造。`Data`、`Date` 只用于比较，不保证能写回。
    init(foundation value: Any) {
        switch value {
        case let number as NSNumber: self = Self.fromNumber(number)
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map(SyncValue.init(foundation:)))
        case let map as [String: Any]: self = .object(map.mapValues(SyncValue.init(foundation:)))
        case let data as Data: self = Self.fromData(data)
        case let date as Date: self = .object(["$date": .double(date.timeIntervalSince1970)])
        default: self = .null
        }
    }

    /// 由 JSON 字节构造；字节不是合法 JSON 时返回 nil。
    init?(jsonData: Data) {
        guard let parsed = try? JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed]) else { return nil }
        self.init(foundation: parsed)
    }

    private static func fromNumber(_ number: NSNumber) -> SyncValue {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
        if CFNumberIsFloatType(number) { return .double(number.doubleValue) }
        return .int(number.int64Value)
    }

    /// plist 里的 `Data` 多为 JSONEncoder 的产物，解析成 JSON 后再比较，避免字典键序差异被误判为修改。
    private static func fromData(_ data: Data) -> SyncValue {
        if let first = data.first, first == UInt8(ascii: "{") || first == UInt8(ascii: "["),
           let parsed = SyncValue(jsonData: data) {
            return .object(["$json": parsed])
        }
        return .object(["$data": .string(data.base64EncodedString())])
    }

    /// 可交给 `JSONSerialization` 的对象。
    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let flag): return flag
        case .int(let number): return number
        case .double(let number): return number
        case .string(let text): return text
        case .array(let list): return list.map(\.foundationValue)
        case .object(let map): return map.mapValues(\.foundationValue)
        }
    }

    /// 序列化为 JSON 字节（供 `JSONDecoder` 解码成具体类型）。
    func jsonData() throws -> Data {
        try JSONSerialization.data(withJSONObject: foundationValue, options: [.fragmentsAllowed])
    }

    var objectValue: [String: SyncValue]? {
        if case .object(let map) = self { return map }
        return nil
    }

    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    // MARK: 规范化 JSON 与哈希

    var canonicalJSON: String {
        var out = ""
        write(to: &out)
        return out
    }

    /// 规范化 JSON 的 SHA-256（小写十六进制）。
    var sha256: String {
        SHA256.hash(data: Data(canonicalJSON.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 两个可能不存在的值是否相同（`nil` 表示 ⊥）。
    static func same(_ lhs: SyncValue?, _ rhs: SyncValue?) -> Bool {
        lhs?.canonicalJSON == rhs?.canonicalJSON
    }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let flag): out += flag ? "true" : "false"
        case .int(let number): out += String(number)
        case .double(let number): out += Self.format(number)
        case .string(let text): Self.writeString(text, to: &out)
        case .array(let list): Self.writeArray(list, to: &out)
        case .object(let map): Self.writeObject(map, to: &out)
        }
    }

    private static func format(_ number: Double) -> String {
        guard number.isFinite else { return "null" }
        if number == number.rounded(), abs(number) < integralDoubleLimit { return String(Int64(number)) }
        return "\(number)"
    }

    private static func writeArray(_ list: [SyncValue], to out: inout String) {
        out += "["
        for (index, element) in list.enumerated() {
            if index > 0 { out += "," }
            element.write(to: &out)
        }
        out += "]"
    }

    private static func writeObject(_ map: [String: SyncValue], to out: inout String) {
        out += "{"
        let keys = map.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        for (index, key) in keys.enumerated() {
            if index > 0 { out += "," }
            writeString(key, to: &out)
            out += ":"
            map[key]?.write(to: &out)
        }
        out += "}"
    }

    private static func writeString(_ text: String, to out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out += escapeControl(scalar)
            }
        }
        out += "\""
    }

    private static func escapeControl(_ scalar: Unicode.Scalar) -> String {
        guard scalar.value < firstPrintableScalar else { return String(scalar) }
        return String(format: "\\u%04x", scalar.value)
    }
}
