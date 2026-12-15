import Foundation

public struct PointEncoding: Codable, Equatable, Sendable {
    public let type: String
    public let order: String
    public let base: Int
    public var width: Int { order.count / 2 }

    public static func orders(_ type: String) -> [String] {
        switch type {
        case "UInt16", "Int16", "Hex": ["AB"]
        case "UInt32", "Int32", "Float32": ["ABCD", "BADC", "CDAB", "DCBA"]
        case "UInt64", "Int64", "Float64": ["ABCDEFGH", "BADCFEHG", "GHEFCDAB", "HGFEDCBA"]
        default: []
        }
    }

    public init?(type: String, order: String, base: Int) {
        guard Self.orders(type).contains(order), (0...1).contains(base) else { return nil }
        self.type = type
        self.order = order
        self.base = base
    }

    private enum CodingKeys: String, CodingKey { case type, order, base }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let spec = try PointEncoding(type: c.decode(String.self, forKey: .type),
                                           order: c.decode(String.self, forKey: .order),
                                           base: c.decode(Int.self, forKey: .base)) else {
            throw DecodingError.dataCorruptedError(forKey: .order, in: c, debugDescription: "Invalid register encoding")
        }
        self = spec
    }

    public init(_ format: ModbusFormat, swap: Bool, base: Int = 0) {
        type = format.rawValue
        order = format.is32Bit ? (swap ? "CDAB" : "ABCD") : "AB"
        self.base = base == 1 ? 1 : 0
    }

    func decode(_ words: ArraySlice<UInt16>, address: Int) -> ModbusFormat.Row {
        let raw = words.map { String(format: "%04X", $0) }.joined(separator: " ")
        let bytes = words.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
        let bits = order.utf8.reduce(UInt64(0)) { ($0 << 8) | UInt64(bytes[Int($1) - 65]) }
        let value: String = switch type {
        case "Float64": String(Double(bitPattern: bits))
        case "Float32": String(Float(bitPattern: UInt32(bits)))
        case "Int64": String(Int64(bitPattern: bits))
        case "Int32": String(Int32(bitPattern: UInt32(bits)))
        case "Int16": String(Int16(bitPattern: UInt16(bits)))
        case "Hex": "0x" + raw
        default: String(bits)
        }
        return .init(address: address, raw: raw, value: value)
    }
}

extension ModbusFormat {
    public func pointRows(_ regs: [UInt16], start: Int, wordSwap: Bool, labels: [Int: ModbusLabel]) -> [Row] {
        guard labels.values.contains(where: { $0.encoding != nil }) else {
            return rows(regs, start: start, wordSwap: wordSwap)
        }
        var result: [Row] = []
        let fallback = PointEncoding(self, swap: wordSwap)
        // 若讀取從多字點位中間開始，不能把尾端誤當成獨立的點位。
        var i = 0
        for a in max(0, start - 3)..<max(0, start) {
            if let spec = labels[a]?.encoding { i = max(i, a + spec.width - start) }
        }
        while i < regs.count {
            let address = start + i
            let explicit = labels[address]?.encoding
            var spec = explicit ?? fallback
            if explicit == nil && spec.width == 2 && labels[address+1] != nil {
                spec = PointEncoding(.uint16, swap: false)
            }
            guard spec.width > 0, i + spec.width <= regs.count else { break }
            result.append(spec.decode(regs[i..<(i + spec.width)], address: address))
            i += spec.width
        }
        return result
    }
}

public enum PointTemplate {
    public struct Entry: Identifiable, Sendable {
        public let id: Int // CSV 起始行
        public let table: ModbusTable
        public let address: Int
        public var label: ModbusLabel
        public var error: String?
        public var range: Range<Int> { address..<(address + (label.encoding?.width ?? 1)) }
    }

    public static let header = "version,table,address,base,name,type,order,scale,offset,unit"
    public static let example = """
    version,table,address,base,name,type,order,scale,offset,unit
    1,holdingRegisters,100,0,線電壓,UInt16,AB,0.1,0,V
    1,holdingRegisters,101,0,線電流,UInt16,AB,0.01,0,A
    1,holdingRegisters,102,0,總有功功率,Float32,CDAB,1,0,kW
    1,holdingRegisters,104,0,累計用電,UInt32,ABCD,0.1,0,kWh
    1,holdingRegisters,106,0,頻率,UInt16,AB,0.01,0,Hz
    """

    public static func capture(_ labels: [Int: ModbusLabel], table: ModbusTable, fallback: PointEncoding) -> [Entry] {
        labels.keys.sorted().enumerated().map { i, address in
            var label = labels[address]!
            if label.encoding == nil { label.encoding = table.isBits ? PointEncoding(.uint16, swap: false) : fallback }
            return Entry(id: i+2, table: table, address: address, label: label)
        }
    }

    // Keep spreadsheet formulas inert. Double an existing leading apostrophe for round trips.
    private static func escaped(_ s: String) -> String {
        guard let first = s.trimmingCharacters(in: .whitespacesAndNewlines).first,
              "=+-@'".contains(first) else { return s }
        return "'" + s
    }

    private static func unescaped(_ s: String) -> String {
        guard s.first == "'" else { return s }
        let tail = String(s.dropFirst())
        return escaped(tail) == s ? tail : s
    }

    public static func csv(_ entries: [Entry]) -> String {
        var lines = [header]
        for e in entries {
            guard let spec = e.label.encoding, e.error == nil else { continue }
            let fields = ["1", e.table.rawValue, String(e.address + spec.base), String(spec.base),
                          escaped(e.label.name), spec.type, spec.order, String(e.label.scale), String(e.label.offset), escaped(e.label.unit)]
            lines.append(fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    public static func parse(_ input: String) throws -> [Entry] {
        guard input.utf8.count <= 2_000_000 else { throw ModbusError.invalid(String(localized: "CSV 超過 2 MB")) }
        var result: [Entry] = []
        var occupied: [ModbusTable: [Int: Int]] = [:]
        var line = 1, first = 1, fields: [String] = [], field = ""
        var quoted = false, closed = false, malformed = false
        let syntax = String(localized: "CSV 欄位或引號錯誤")
        let duplicate = String(localized: "位址重複或重疊")
        func finish() throws {
            let f = fields + [field]
            defer { fields = []; field = ""; closed = false; malformed = false }
            if first == 1 {
                guard !malformed, f == header.components(separatedBy: ",") else {
                    throw ModbusError.invalid(String(localized: "第 1 行標題錯誤，請參考 CSV 範例"))
                }
                return
            }
            if f == [""] && !malformed && !closed { return }
            guard result.count < 10000 else { throw ModbusError.invalid(String(localized: "最多 10000 筆點位")) }
            var e = Entry(id: first, table: .holdingRegisters, address: 0, label: .init(name: ""), error: syntax)
            defer { result.append(e) }
            guard !malformed, f.count == 10 else { return }
            guard f[0] == "1", let table = ModbusTable(rawValue: f[1]) else {
                e.error = String(localized: "版本或資料表錯誤"); return
            }
            guard let base = Int(f[3]), let spec = PointEncoding(type: f[5], order: f[6], base: base),
                  !table.isBits || spec.type == "UInt16" else {
                e.error = String(localized: "起算、型別或排列錯誤"); return
            }
            guard let n = Int(f[2]), n >= base, n - base <= 65536 - spec.width else {
                e.error = String(localized: "位址超出範圍"); return
            }
            guard let scale = Double(f[7]), scale.isFinite, let offset = Double(f[8]), offset.isFinite else {
                e.error = String(localized: "倍率或偏移無效"); return
            }
            var label = ModbusLabel(name: unescaped(f[4]), scale: scale, offset: offset, unit: unescaped(f[9]))
            label.encoding = spec
            e = Entry(id: first, table: table, address: n - base, label: label)
            for a in e.range {
                if let other = occupied[table]?[a] {
                    result[other].error = duplicate
                    e.error = duplicate
                } else { occupied[table, default: [:]][a] = result.count }
            }
        }
        for c in input.dropFirst(input.first == "\u{feff}" ? 1 : 0) {
            let newline = c == "\n" || c == "\r" || c == "\r\n"
            if quoted {
                if c == "\"" { quoted = false; closed = true } else { field.append(c) }
            } else if newline {
                try finish()
                first = line + 1
            } else if c == "," {
                guard fields.count < 128 else { throw ModbusError.invalid("\(first) · \(syntax)") }
                fields.append(field); field = ""; closed = false
            } else if c == "\"" && (field.isEmpty || closed) {
                if closed { field.append(c) }
                quoted = true; closed = false
            } else {
                if closed || c == "\"" { malformed = true }
                field.append(c)
            }
            if newline { line += 1 }
        }
        malformed = malformed || quoted
        try finish()
        guard !result.isEmpty else { throw ModbusError.invalid(String(localized: "沒有點位")) }
        return result
    }

    public typealias Map = [ModbusTable: [Int: ModbusLabel]]
    public static func load(host: String, unit: UInt8, defaults: UserDefaults = .standard) -> Map {
        Dictionary(uniqueKeysWithValues: ModbusTable.allCases.map {
            ($0, ModbusLabels.load(host: host, unit: unit, table: $0, defaults: defaults))
        })
    }

    public struct Review: Identifiable {
        public let entry: Entry
        public let existing: ModbusLabel?
        public let error: String?
        public var id: Int { entry.id }
        public var status: Int { error != nil ? 3 : existing != nil ? 2 : 1 }
        public func included(_ replace: Set<Int>) -> Bool { status == 1 || (status == 2 && replace.contains(id)) }
    }

    public static func review(_ entries: [Entry], against target: Map) -> [Review] {
        entries.map { e in
            let map = target[e.table] ?? [:]
            var error = e.error
            if error == nil {
                for a in max(0,e.address - 3)..<e.range.upperBound where a != e.address {
                    if let other = map[a], a + (other.encoding?.width ?? 1) > e.address {
                        error = String(localized: "與既有點位範圍重疊")
                    }
                }
            }
            return Review(entry: e, existing: map[e.address], error: error)
        }
    }

    public static func apply(_ reviews: [Review], replacing: Set<Int>, snapshot: Map,
                             host: String, unit: UInt8, defaults: UserDefaults = .standard) throws {
        guard snapshot == load(host: host, unit: unit, defaults: defaults) else {
            throw ModbusError.invalid(String(localized: "目標已變更，請重新預覽"))
        }
        var updated = snapshot
        for r in reviews where r.included(replacing) {
            updated[r.entry.table, default: [:]][r.entry.address] = r.entry.label
        }
        for (table, labels) in updated where labels != snapshot[table] {
            ModbusLabels.save(labels, host: host, unit: unit, table: table, defaults: defaults)
        }
    }
}
