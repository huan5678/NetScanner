import Foundation

/// SNMP 物件識別碼，例如 1.3.6.1.2.1.1.5.0
public struct OID: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public var parts: [UInt32]

    public init(_ parts: [UInt32]) { self.parts = parts }

    /// 解析 "1.3.6.1.2.1" 或 ".1.3.6.1"；格式錯誤回傳 nil
    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let body = t.hasPrefix(".") ? String(t.dropFirst()) : t
        let p = body.split(separator: ".", omittingEmptySubsequences: false).map { UInt32($0) }
        guard p.count >= 2, !p.contains(nil), let first = p[0], first <= 2 else { return nil }
        parts = p.map { $0! }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// self 是否為 other 的前綴（含相等）
    public func isPrefix(of other: OID) -> Bool {
        other.parts.count >= parts.count && Array(other.parts.prefix(parts.count)) == parts
    }

    public static func < (a: OID, b: OID) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }

    public func appending(_ more: UInt32...) -> OID { OID(parts + more) }
}

/// SNMP 變數值（SMIv2 型別與 v2 例外）
public enum SNMPValue: Hashable, Sendable {
    case integer(Int64)
    case octets([UInt8])
    case null
    case oid(OID)
    case ipAddress([UInt8])
    case counter32(UInt32)
    case gauge32(UInt32)
    case timeTicks(UInt32)
    case opaque([UInt8])
    case counter64(UInt64)
    case noSuchObject, noSuchInstance, endOfMibView

    public var typeName: String {
        switch self {
        case .integer: "INTEGER"
        case .octets: "OCTET STRING"
        case .null: "NULL"
        case .oid: "OID"
        case .ipAddress: "IpAddress"
        case .counter32: "Counter32"
        case .gauge32: "Gauge32"
        case .timeTicks: "TimeTicks"
        case .opaque: "Opaque"
        case .counter64: "Counter64"
        case .noSuchObject: "noSuchObject"
        case .noSuchInstance: "noSuchInstance"
        case .endOfMibView: "endOfMibView"
        }
    }

    /// 給人看的值：可列印的字串直接顯示，否則以 hex 顯示
    public var display: String {
        switch self {
        case .integer(let v): return String(v)
        case .octets(let b):
            if !b.isEmpty, let s = String(bytes: b, encoding: .utf8),
               s.unicodeScalars.allSatisfy({ $0.value >= 0x20 || $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
                return s.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            }
            return b.map { String(format: "%02X", $0) }.joined(separator: b.count == 6 ? ":" : " ")
        case .null: return ""
        case .oid(let o): return SNMPNames.name(for: o)
        case .ipAddress(let b): return b.map(String.init).joined(separator: ".")
        case .counter32(let v), .gauge32(let v): return String(v)
        case .timeTicks(let t):
            let cs = t % 100, s = t / 100
            return String(format: "%dd %02d:%02d:%02d.%02d", s / 86400, s / 3600 % 24, s / 60 % 60, s % 60, cs)
        case .opaque(let b): return b.map { String(format: "%02X", $0) }.joined(separator: " ")
        case .counter64(let v): return String(v)
        case .noSuchObject, .noSuchInstance, .endOfMibView: return typeName
        }
    }
}

public struct SNMPVarBind: Hashable, Sendable {
    public let oid: OID
    public let value: SNMPValue
    public init(oid: OID, value: SNMPValue) { self.oid = oid; self.value = value }
}

enum BERError: Error { case malformed }

/// ASN.1 BER 編碼／解碼（只實作 SNMP 用到的部分）
enum BER {
    // MARK: 編碼

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }

    static func sequence(_ items: [[UInt8]], tag: UInt8 = 0x30) -> [UInt8] { tlv(tag, items.flatMap { $0 }) }

    /// 有號整數，最短的二補數表示
    static func integer(_ v: Int64, tag: UInt8 = 0x02) -> [UInt8] {
        var bytes = withUnsafeBytes(of: v.bigEndian, Array.init)
        while bytes.count > 1, (bytes[0] == 0x00 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0) {
            bytes.removeFirst()
        }
        return tlv(tag, bytes)
    }

    /// 無號整數（Counter/Gauge/TimeTicks/Counter64），最高位元為 1 時補 0x00
    static func unsigned(_ v: UInt64, tag: UInt8) -> [UInt8] {
        var bytes = withUnsafeBytes(of: v.bigEndian, Array.init)
        while bytes.count > 1, bytes[0] == 0, bytes[1] & 0x80 == 0 { bytes.removeFirst() }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(tag, bytes)
    }

    static func octets(_ b: [UInt8], tag: UInt8 = 0x04) -> [UInt8] { tlv(tag, b) }

    static func oid(_ o: OID) -> [UInt8] {
        let p = o.parts
        var out: [UInt8] = [UInt8(p[0] * 40 + (p.count > 1 ? p[1] : 0))]
        for var v in p.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 { chunk.insert(UInt8(v & 0x7F) | 0x80, at: 0); v >>= 7 }
            out += chunk
        }
        return tlv(0x06, out)
    }

    static func value(_ v: SNMPValue) -> [UInt8] {
        switch v {
        case .integer(let i): integer(i)
        case .octets(let b): octets(b)
        case .null: [0x05, 0x00]
        case .oid(let o): oid(o)
        case .ipAddress(let b): tlv(0x40, b)
        case .counter32(let c): unsigned(UInt64(c), tag: 0x41)
        case .gauge32(let g): unsigned(UInt64(g), tag: 0x42)
        case .timeTicks(let t): unsigned(UInt64(t), tag: 0x43)
        case .opaque(let b): tlv(0x44, b)
        case .counter64(let c): unsigned(c, tag: 0x46)
        case .noSuchObject: [0x80, 0x00]
        case .noSuchInstance: [0x81, 0x00]
        case .endOfMibView: [0x82, 0x00]
        }
    }

    // MARK: 解碼

    /// 依序讀出 TLV。content 是原陣列的 slice，索引即為在整個訊息中的位置（驗證 SNMPv3 簽章時要用）。
    struct Reader {
        let data: ArraySlice<UInt8>
        var pos: Int

        init(_ data: ArraySlice<UInt8>) { self.data = data; pos = data.startIndex }
        init(_ bytes: [UInt8]) { self.init(bytes[...]) }

        var atEnd: Bool { pos >= data.endIndex }

        mutating func read() throws -> (tag: UInt8, content: ArraySlice<UInt8>) {
            guard pos + 2 <= data.endIndex else { throw BERError.malformed }
            let tag = data[pos]
            var len = Int(data[pos + 1])
            var start = pos + 2
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n >= 1, n <= 4, start + n <= data.endIndex else { throw BERError.malformed }
                len = data[start..<start + n].reduce(0) { $0 << 8 | Int($1) }
                start += n
            }
            guard start + len <= data.endIndex else { throw BERError.malformed }
            pos = start + len
            return (tag, data[start..<start + len])
        }

        mutating func expect(_ tag: UInt8) throws -> ArraySlice<UInt8> {
            let t = try read()
            guard t.tag == tag else { throw BERError.malformed }
            return t.content
        }

        mutating func readInt() throws -> Int64 { try BER.signed(try expect(0x02)) }
        mutating func readOctets() throws -> [UInt8] { Array(try expect(0x04)) }
        mutating func readSequence(_ tag: UInt8 = 0x30) throws -> Reader { Reader(try expect(tag)) }
    }

    static func signed(_ c: ArraySlice<UInt8>) throws -> Int64 {
        guard !c.isEmpty, c.count <= 8 else { throw BERError.malformed }
        var v: Int64 = c.first! & 0x80 != 0 ? -1 : 0
        for b in c { v = v << 8 | Int64(b) }
        return v
    }

    static func unsignedValue(_ c: ArraySlice<UInt8>) throws -> UInt64 {
        guard !c.isEmpty, c.count <= 9 else { throw BERError.malformed }
        return c.reduce(0) { $0 << 8 | UInt64($1) }
    }

    static func decodeOID(_ c: ArraySlice<UInt8>) throws -> OID {
        guard let first = c.first else { throw BERError.malformed }
        var parts: [UInt32] = first < 80 ? [UInt32(first / 40), UInt32(first % 40)] : [2, UInt32(first) - 80]
        var v: UInt32 = 0
        for b in c.dropFirst() {
            guard v < (1 << 25) else { throw BERError.malformed }
            v = v << 7 | UInt32(b & 0x7F)
            if b & 0x80 == 0 { parts.append(v); v = 0 }
        }
        return OID(parts)
    }

    static func decodeValue(tag: UInt8, _ c: ArraySlice<UInt8>) throws -> SNMPValue {
        switch tag {
        case 0x02: return .integer(try signed(c))
        case 0x04: return .octets(Array(c))
        case 0x05: return .null
        case 0x06: return .oid(try decodeOID(c))
        case 0x40: return .ipAddress(Array(c))
        case 0x41: return .counter32(UInt32(truncatingIfNeeded: try unsignedValue(c)))
        case 0x42: return .gauge32(UInt32(truncatingIfNeeded: try unsignedValue(c)))
        case 0x43: return .timeTicks(UInt32(truncatingIfNeeded: try unsignedValue(c)))
        case 0x44: return .opaque(Array(c))
        case 0x46: return .counter64(try unsignedValue(c))
        case 0x80: return .noSuchObject
        case 0x81: return .noSuchInstance
        case 0x82: return .endOfMibView
        default: return .opaque(Array(c))
        }
    }
}
