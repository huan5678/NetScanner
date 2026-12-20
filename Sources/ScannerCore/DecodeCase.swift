import Foundation

/// A local fixture. It deliberately has no endpoint, writer or path into ReportEvidence.
public struct DecodeCase: Identifiable, Equatable, Codable, Sendable {
    public enum Pattern: String, CaseIterable, Codable, Sendable {
        case fixed, ramp, wave, interruption
        public var title: String {
            switch self {
            case .fixed: String(localized:"固定值")
            case .ramp: String(localized:"斜坡")
            case .wave: String(localized:"波形")
            case .interruption: String(localized:"通訊中斷")
            }
        }
    }
    public enum Outcome: String, Sendable {
        case match, mismatch, gap, invalid, unchecked
        public var title: String {
            switch self {
            case .match: String(localized:"符合")
            case .mismatch: String(localized:"不符合")
            case .gap: String(localized:"通訊中斷")
            case .invalid: String(localized:"格式異常")
            case .unchecked: String(localized:"未指定預期值")
            }
        }
    }
    public struct Result: Identifiable, Sendable {
        public let id: Int
        public let input: String
        public let expected: String
        public let decoded: String
        public let actual: String
        public let outcome: Outcome
    }

    public private(set) var id = UUID()
    public var name = ""
    public var input = "41C8 0000,25\n41D0 0000,26\n-,\n41D8 0000,27"
    public var type = "Float32"
    public var order = "ABCD"
    public var radix = 16
    public var scale = "1"
    public var offset = "0"
    public var unit = "°C"
    public var tolerance = "0"
    public static let types = ["UInt16","Int16","UInt32","Int32","Float32","UInt64","Int64","Float64"]
    public static let limit = 1000
    public init() {}

    public static func orders(_ type: String) -> [String] {
        ["UInt16","Int16"].contains(type) ? ["AB","BA"] : PointEncoding.orders(type)
    }

    public func copy() -> Self {
        var next = self
        next.id = UUID()
        return next
    }

    public mutating func generate(_ pattern: Pattern) {
        type = "UInt16"
        order = "AB"
        radix = 10
        scale = "0.1"
        offset = "0"
        unit = "°C"
        tolerance = "0"
        input = (0..<24).map { i in
            let n: Int
            switch pattern {
            case .fixed: n = 250
            case .ramp: n = 200 + i * 5
            case .wave: n = 250 + Int((40 * sin(Double(i) * .pi / 6)).rounded())
            case .interruption:
                if (8...12).contains(i) { return "-," }
                n = 250
            }
            return "\(n),\(n/10).\(n%10)"
        }.joined(separator:"\n")
    }

    public mutating func loadCSV(_ text: String) throws {
        let rows = try SiteCSV.read(text,header:["registers","expected"])
        guard rows.count <= Self.limit, rows.allSatisfy({ $0.count == 2 && $0.allSatisfy { field in
            field.count <= 128 && !field.contains(",") && !field.contains(where:\.isNewline)
        } }) else { throw CocoaError(.fileReadCorruptFile) }
        input = rows.map { $0.joined(separator:",") }.joined(separator:"\n")
    }

    public mutating func loadSamples(_ samples: [ReplayEntry]) throws {
        guard samples.contains(where: { $0.registers != nil }) else { throw CocoaError(.fileReadCorruptFile) }
        radix = 16
        scale = "1"
        offset = "0"
        unit = samples.compactMap(\.unit).first ?? ""
        let subset = samples.suffix(Self.limit)
        input = subset.map { sample in
            guard let raw = sample.registers else { return "-," }
            return raw.map { String(format:"%04X",$0) }.joined(separator:" ") + ","
        }.joined(separator:"\n")
        guard let width = samples.compactMap(\.registers).first?.count else { return }
        type = "UInt\(width*16)"
        order = PointEncoding.orders(type).first ?? ""
    }

    public func run() throws -> [Result] {
        guard [2,10,16].contains(radix), Self.types.contains(type),
              Self.orders(type).contains(order), let spec = PointEncoding(type:type,order:order == "BA" ? "AB" : order,base:0),
              let factor = Self.number(scale), let shift = Self.number(offset),
              let epsilon = Self.number(tolerance), epsilon >= 0,
              name.count <= 100, unit.count <= 40, input.utf8.count <= 256_000 else { throw CocoaError(.fileReadCorruptFile) }
        let lines = input.split(whereSeparator:\.isNewline)
        guard !lines.isEmpty, lines.count <= Self.limit else { throw CocoaError(.fileReadTooLarge) }
        return lines.enumerated().map { i, line in
            let cells = line.split(separator:",",omittingEmptySubsequences:false).map { $0.trimmingCharacters(in:.whitespaces) }
            let raw = cells[0]
            let expected = cells.count == 2 ? cells[1] : ""
            func result(_ status: Outcome, _ decoded: String = "—", _ actual: String = "—") -> Result {
                Result(id:i+1,input:raw,expected:expected,decoded:decoded,actual:actual,outcome:status)
            }
            guard cells.count <= 2, raw.count <= 128 else { return result(.invalid) }
            if raw == "-" { return result(.gap) }
            let words = raw.split(whereSeparator:\.isWhitespace)
            let values = words.compactMap { UInt16($0,radix:radix) }
            guard values.count == spec.width, words.count == values.count else { return result(.invalid) }
            let ordered = order == "BA" ? values.map(\.byteSwapped) : values
            let original = spec.decode(ordered[...],address:0).value
            if type.hasPrefix("Float") {
                guard let x = Double(original), x.isFinite, let factor = Double(scale), let shift = Double(offset),
                      let eps = Double(tolerance) else { return result(.invalid,original) }
                let scaled = x * factor + shift
                guard scaled.isFinite else { return result(.invalid,original) }
                let text = String(scaled)
                if expected.isEmpty { return result(.unchecked,original,text) }
                guard let target = Double(expected), target.isFinite else { return result(.invalid,original,text) }
                return result(abs(scaled-target) <= eps ? .match : .mismatch,original,text)
            }
            guard let x = Self.number(original) else { return result(.invalid,original) }
            let scaled = x * factor + shift
            guard !scaled.isNaN else { return result(.invalid,original) }
            let display = NSDecimalNumber(decimal:scaled).stringValue
            if expected.isEmpty { return result(.unchecked, original,display) }
            guard let target = Self.number(expected) else { return result(.invalid,original,display) }
            let delta = max(target,scaled) - min(target,scaled)
            return result(!delta.isNaN && delta <= epsilon ? .match : .mismatch,original,display)
        }
    }

    private static func number(_ text: String) -> Decimal? {
        guard text.utf8.count <= 48, text.allSatisfy({ "0123456789+-.eE".contains($0) }), let value = Double(text), value.isFinite,
              let exact = Decimal(string:text,locale:Locale(identifier:"en_US_POSIX")),
              !exact.isNaN, value == 0 || exact != 0 else { return nil }
        return exact
    }

    public func report() throws -> [[String]] {
        let header = [String(localized:"模擬"),String(localized:"案例名稱"),"#","HEX/DEC/BIN",
                      String(localized:"原始暫存器"),String(localized:"資料型別"),String(localized:"排列"),
                      String(localized:"倍率"),String(localized:"偏移"),String(localized:"單位"),
                      String(localized:"解碼值"),String(localized:"預期值"),String(localized:"換算值"),
                      String(localized:"容許誤差"),String(localized:"比較結果")]
        return [header] + (try run()).map { r in
            [String(localized:"模擬，禁止用於驗收"),name,String(r.id),String(radix),r.input,type,order,scale,offset,unit,
             r.decoded,r.expected,r.actual,tolerance,r.outcome.title]
        }
    }
}
