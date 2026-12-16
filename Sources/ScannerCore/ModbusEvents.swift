import Foundation

/// 僅保留可分類的通訊結果，不保存封包或任意錯誤字串。
public enum PollStatus: Equatable, Codable, Sendable {
    case connected, timeout, connectionFailed, malformed, exception(UInt8, UInt8), paused, recovered

    public init(_ error: ModbusError) {
        switch error {
        case .connect: self = .connectionFailed
        case .timeout: self = .timeout
        case .exception(let fn, let code): self = .exception(fn, code)
        case .malformed, .invalid: self = .malformed
        }
    }

    public var failed: Bool { self != .connected && self != .recovered && self != .paused }

    public var title: String {
        switch self {
        case .connected: String(localized: "讀取成功")
        case .timeout: String(localized: "逾時")
        case .connectionFailed: String(localized: "連線失敗")
        case .malformed: String(localized: "格式異常")
        case .exception(let fn, let code): String(localized: "設備例外") + " FC \(fn) / \(code)"
        case .paused: String(localized: "已暫停")
        case .recovered: String(localized: "恢復讀取")
        }
    }
}

public struct PollEvent: Identifiable, Equatable, Codable, Sendable {
    public let status: PollStatus
    public let start: Date
    public private(set) var end: Date
    public private(set) var count: Int
    public var id: Date { start }

    init(_ read: ModbusTrend.Read) {
        status = read.status
        start = read.t
        end = read.t
        count = 1
    }

    mutating func extend(to t: Date, repeated: Bool) {
        end = t
        if repeated { count += 1 }
    }
}

extension ModbusTrend {
    public struct Source: Equatable, Sendable {
        public let siteID: String
        public let hostKey: String
        public let ip: String
        public let port: UInt16
        public let unit: UInt8
        public let table: ModbusTable
        public let interval: TimeInterval

        public init(siteID: String, hostKey: String, ip: String, port: UInt16, unit: UInt8, table: ModbusTable, interval: Double) {
            self.siteID = siteID
            self.hostKey = hostKey
            self.ip = ip
            self.port = port
            self.unit = unit
            self.table = table
            self.interval = interval
        }
    }

    public var events: [PollEvent] {
        var result: [PollEvent] = []
        var active = false
        for read in reads {
            if active, let last = result.last {
                if last.status == read.status {
                    result[result.count-1].extend(to: read.t, repeated: true)
                    continue
                }
                if read.status != .paused {
                    result[result.count-1].extend(to: read.t, repeated: false)
                }
            }
            active = read.status.failed
            if active || read.status == .recovered { result.append(PollEvent(read)) }
        }
        return result
    }

    public struct Point {
        public let current: Double?
        public let last: Double?
        public let time: Date?
        public let expired: Bool
    }

    public func point(_ index: Int, at position: Int, now: Date, cycles: Int, label: ModbusLabel?) -> Point {
        guard reads.indices.contains(position) else { return Point(current: nil, last: nil, time: nil, expired: false) }
        for i in stride(from: position, through: 0, by: -1) {
            let read = reads[i]
            guard let v = read.value(index, label: label) else { continue }
            let expired = now.timeIntervalSince(read.t) >= Double(cycles) * (source?.interval ?? 1)
            return Point(current: i == position && !expired ? v : nil, last: v, time: read.t, expired: expired)
        }
        return Point(current: nil, last: nil, time: nil, expired: false)
    }

    public func isFresh(at now: Date, cycles: Int) -> Bool {
        guard let source, let last = reads.last, last.regs != nil, cycles > 0 else { return false }
        let age = now.timeIntervalSince(last.t)
        return age >= 0 && age < source.interval * Double(cycles)
    }

    public func evidence(matching expected: Source, at now: Date, cycles: Int,
                         selected: Set<Int>, labels: [Int: ModbusLabel]) -> ReportEvidence? {
        guard source == expected, isFresh(at: now, cycles: cycles), let read = reads.last else { return nil }
        let rows: [ReportEvidence.Reading] = addresses.enumerated().compactMap { i, address in
            guard selected.contains(address) else { return nil }
            let label = labels[address]
            // 十進位倍率恰好落在驗收上限時，避免二進位乘法多出一個 ULP 造成誤判。
            let value = read.value(i, label: label).map { scaled -> Double in
                guard let label, let raw = read.value(i, label: nil),
                      let x = Decimal(string: String(raw)), let scale = Decimal(string: String(label.scale)),
                      let offset = Decimal(string: String(label.offset)) else { return scaled }
                return Double((x * scale + offset).description).flatMap { $0.isFinite ? $0 : nil } ?? scaled
            }
            return .init("\(address) " + (label?.name ?? ""), value: value,
                         unit: label?.unit ?? "", time: read.t)
        }
        guard rows.contains(where: { $0.value != nil }) else { return nil }
        return ReportEvidence(siteID: expected.siteID, kind: .modbus,
                              source: "\(expected.ip):\(expected.port) · Unit \(expected.unit) · \(expected.table.rawValue)",
                              time: read.t, readings: rows, pollEvents: events)
    }

    /// 圖表、CSV 與驗收報告共用顯示精度，判定仍使用原本的數值。
    public static func display(_ value: Double, label: ModbusLabel? = nil, locale: Locale = .current) -> String {
        guard value.isFinite else { return "—" }
        let decimals = label?.decimals ?? 0
        if value != 0 && (abs(value) < 0.000000001 || abs(value) >= 1e15) {
            return String(value)
        }
        return value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(decimals...9)))
    }

    public func eventCSV(selected: Set<Int>, labels: [Int: ModbusLabel], format: ModbusFormat, wordSwap: Bool, start: Int) -> [[String]] {
        guard let source else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let columns = addresses.indices.filter { selected.contains(addresses[$0]) }
        var output: [[String]] = []
        for read in reads {
            let stamp = iso.string(from: read.t)
            let rows = read.regs.map { format.pointRows($0, start: start, wordSwap: wordSwap, labels: labels) } ?? []
            for i in columns {
                let address = addresses[i]
                let label = labels[address] ?? ModbusLabel(name: "")
                let scaled = read.value(i, label: label).map { Self.display($0, label: label, locale: Locale(identifier: "en_US_POSIX")) } ?? ""
                let identity = [stamp, source.ip, String(source.port), String(source.unit), source.table.rawValue]
                let fields = [String(address), label.name, String(label.scale), String(label.offset), label.unit]
                let row = rows.indices.contains(i) ? rows[i] : nil
                output.append(identity + fields + [row?.raw ?? "", row?.value ?? "", scaled, read.status.title])
            }
        }
        return output
    }
}

extension ModbusTrend.Read {
    public func value(_ index: Int, label: ModbusLabel?) -> Double? {
        guard let values, values.indices.contains(index) else { return nil }
        let value = label?.apply(values[index]) ?? values[index]
        return value.isFinite ? value : nil
    }
}
