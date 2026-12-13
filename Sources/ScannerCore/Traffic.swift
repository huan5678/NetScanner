import Foundation

/// 交換器／路由器的一個介面（IF-MIB）
public struct NetInterface: Identifiable, Equatable, Sendable {
    public let index: UInt32
    public var name: String          // ifName，沒有就用 ifDescr
    public var alias: String         // ifAlias（管理者寫的說明）
    public var up: Bool              // ifOperStatus == up(1)
    public var speedMbps: Double?    // ifHighSpeed，沒有就用 ifSpeed；0 = 不知道
    public var id: UInt32 { index }

    public init(index: UInt32, name: String, alias: String = "", up: Bool, speedMbps: Double?) {
        self.index = index
        self.name = name
        self.alias = alias
        self.up = up
        self.speedMbps = speedMbps
    }
}

/// 用 SNMP 讀介面清單與流量計數器，換算成速率
public enum Traffic {
    static let ifDescr = OID("1.3.6.1.2.1.2.2.1.2")!
    static let ifSpeed = OID("1.3.6.1.2.1.2.2.1.5")!
    static let ifOperStatus = OID("1.3.6.1.2.1.2.2.1.8")!
    static let ifInOctets = OID("1.3.6.1.2.1.2.2.1.10")!
    static let ifOutOctets = OID("1.3.6.1.2.1.2.2.1.16")!
    static let ifName = OID("1.3.6.1.2.1.31.1.1.1.1")!
    static let ifHCInOctets = OID("1.3.6.1.2.1.31.1.1.1.6")!
    static let ifHCOutOctets = OID("1.3.6.1.2.1.31.1.1.1.10")!
    static let ifHighSpeed = OID("1.3.6.1.2.1.31.1.1.1.15")!
    static let ifAlias = OID("1.3.6.1.2.1.31.1.1.1.18")!

    /// 進出的位元組計數器
    public struct Counters: Equatable, Sendable {
        public let inOctets: UInt64
        public let outOctets: UInt64
        public init(_ inOctets: UInt64, _ outOctets: UInt64) { self.inOctets = inOctets; self.outOctets = outOctets }
    }

    /// 一次讀取：每個介面的計數器；wide = 64 位元（ifHC*）
    public struct Reading: Sendable {
        public let t: Date
        public let counters: [UInt32: Counters]
        public let wide: Bool
        public let uptime: UInt32?
        public let health: [UInt32: InterfaceHealth]
        public init(t: Date, counters: [UInt32: Counters], wide: Bool, uptime: UInt32? = nil,
                    health: [UInt32: InterfaceHealth] = [:]) {
            self.t = t
            self.counters = counters
            self.wide = wide
            self.uptime = uptime
            self.health = health
        }
    }

    /// 把各欄 walk 回來的資料組成介面清單（依 ifIndex 排序）
    public static func interfaces(_ rows: [SNMPVarBind]) -> [NetInterface] {
        var m: [UInt32: NetInterface] = [:]
        func entry(_ i: UInt32) -> NetInterface { m[i] ?? NetInterface(index: i, name: "if\(i)", up: false, speedMbps: nil) }
        var names: [UInt32: String] = [:], descrs: [UInt32: String] = [:], high: [UInt32: Double] = [:], low: [UInt32: Double] = [:]
        for vb in rows {
            guard let i = vb.oid.parts.last else { continue }
            let column = OID(Array(vb.oid.parts.dropLast()))
            var e = entry(i)
            switch column {
            case ifDescr: descrs[i] = text(vb.value)
            case ifName: names[i] = text(vb.value)
            case ifAlias: e.alias = text(vb.value)
            case ifOperStatus: e.up = number(vb.value) == 1
            case ifHighSpeed: high[i] = number(vb.value).map { Double($0) }
            case ifSpeed: low[i] = number(vb.value).map { Double($0) / 1_000_000 }
            default: continue
            }
            m[i] = e
        }
        for (i, var e) in m {
            if let n = names[i], !n.isEmpty { e.name = n } else if let d = descrs[i], !d.isEmpty { e.name = d }
            // ifSpeed 最多 4.29 Gbps：超過時設備會回 2^32-1，要看 ifHighSpeed
            let speed = high[i].flatMap { $0 > 0 ? $0 : nil } ?? low[i].flatMap { $0 > 0 ? $0 : nil }
            e.speedMbps = speed
            m[i] = e
        }
        return m.values.sorted { $0.index < $1.index }
    }

    static func text(_ v: SNMPValue) -> String {
        if case .octets(let b) = v { return String(decoding: b, as: UTF8.self).trimmingCharacters(in: .controlCharacters.union(.whitespaces)) }
        return v.display
    }

    static func number(_ v: SNMPValue) -> UInt64? {
        switch v {
        case .integer(let i): i >= 0 ? UInt64(i) : nil
        case .counter32(let c), .gauge32(let c): UInt64(c)
        case .counter64(let c): c
        default: nil
        }
    }

    /// 讀介面清單：各欄分別 walk；ifXTable 不存在（舊設備、v1）時只用 ifTable
    public static func loadInterfaces(_ client: SNMPClient) throws -> [NetInterface] {
        var rows: [SNMPVarBind] = []
        for column in [ifDescr, ifSpeed, ifOperStatus, ifName, ifHighSpeed, ifAlias] {
            try Task.checkCancellation()
            do {
                try client.walk(column, limit: 2_000) { rows.append($0); return !Task.isCancelled }
            } catch where column != ifDescr { continue }
        }
        return interfaces(rows)
    }

    /// 讀計數器；wide 時讀 ifHC*。每個請求最多 10 個介面（20 個變數），避免回應太大
    public static func readCounters(_ client: SNMPClient, indexes: [UInt32], wide: Bool) throws -> [UInt32: Counters] {
        let (inCol, outCol) = wide ? (ifHCInOctets, ifHCOutOctets) : (ifInOctets, ifOutOctets)
        var out: [UInt32: Counters] = [:]
        for chunk in stride(from: 0, to: indexes.count, by: 10).map({ Array(indexes[$0..<min($0 + 10, indexes.count)]) }) {
            try Task.checkCancellation()
            let vbs = try client.get(chunk.flatMap { [inCol.appending($0), outCol.appending($0)] })
            for (k, i) in chunk.enumerated() where 2 * k + 1 < vbs.count {
                if let a = number(vbs[2 * k].value), let b = number(vbs[2 * k + 1].value) { out[i] = Counters(a, b) }
            }
        }
        return out
    }

    /// 設備有沒有 64 位元計數器：v1 沒有；其他版本實際讀一次第一個介面看看
    public static func supportsWide(_ client: SNMPClient, version: SNMPVersion, index: UInt32) -> Bool {
        guard version != .v1, let vbs = try? client.get([ifHCInOctets.appending(index)]),
              case .counter64 = vbs.first?.value else { return false }
        return true
    }

    /// 兩次計數器之間的速率（bps）。32 位元計數器繞回 0 時補回 2^32；64 位元變小代表重設，回傳 nil
    public static func rate(_ prev: UInt64, _ cur: UInt64, seconds: Double, wide: Bool) -> Double? {
        guard seconds > 0 else { return nil }
        let delta: UInt64
        if cur >= prev {
            delta = cur - prev
        } else if !wide, prev <= UInt64(UInt32.max) {
            delta = UInt64(UInt32.max) - prev + cur + 1
        } else {
            return nil
        }
        return Double(delta) * 8 / seconds
    }

    /// 速率顯示：bps 用 kbps／Mbps／Gbps；bytes 用 KB/s、MB/s、GB/s（1000 進位，跟網路設備一致）
    public static func format(_ bps: Double, bytes: Bool = false) -> String {
        let v = bytes ? bps / 8 : bps
        let units = bytes ? ["B/s", "KB/s", "MB/s", "GB/s"] : ["bps", "kbps", "Mbps", "Gbps"]
        var x = v, u = 0
        while x >= 1000 && u < units.count - 1 { x /= 1000; u += 1 }
        let digits = u == 0 ? 0 : x >= 100 ? 0 : x >= 10 ? 1 : 2
        return String(format: "%.\(digits)f %@", x, units[u])
    }
}

/// 持續監看累積的速率：每個介面一條數列，保留最近 1 小時
public struct TrafficHistory: Sendable {
    public static let keep: TimeInterval = 3600

    public struct Point: Equatable, Sendable {
        public let t: Date
        public let inBps: Double?
        public let outBps: Double?
    }

    public private(set) var points: [UInt32: [Point]] = [:]
    public private(set) var reads = 0
    public private(set) var failures = 0
    public private(set) var wide = true
    public private(set) var health = HealthHistory()
    private var last: Traffic.Reading?

    public init() {}

    /// nil = 這次讀取失敗；第一次成功的讀取只當基準，還算不出速率
    public mutating func record(_ r: Traffic.Reading?, at time: Date = Date()) {
        reads += 1
        health.record(r, previous: last, at: r?.t ?? time)
        guard let r else { failures += 1; return }
        wide = r.wide
        if let last {
            let dt = r.t.timeIntervalSince(last.t)
            for (i, c) in r.counters {
                guard let p = last.counters[i] else { continue }
                let reset = r.reset(i, since: last)
                let point = Point(
                    t: r.t,
                    inBps: reset ? nil : Traffic.rate(p.inOctets, c.inOctets, seconds: dt, wide: r.wide),
                    outBps: reset ? nil : Traffic.rate(p.outOctets, c.outOctets, seconds: dt, wide: r.wide)
                )
                var list = points[i, default: []]
                list.append(point)
                // ponytail: 依時間丟掉舊的；一小時最多 1800 筆（2 秒間隔），removeFirst 夠快
                if let cut = list.firstIndex(where: { $0.t >= r.t.addingTimeInterval(-Self.keep) }), cut > 0 { list.removeFirst(cut) }
                points[i] = list
            }
        }
        last = r
    }

    public func series(_ index: UInt32, since: Date) -> [Point] {
        (points[index] ?? []).filter { $0.t >= since }
    }

    public func latest(_ index: UInt32) -> Point? {
        guard let p = points[index]?.last, p.t == health.lastAttempt else { return nil }
        return p
    }

    /// since 之後進或出的最高速率
    public func peak(_ index: UInt32, since: Date) -> Double? {
        series(index, since: since).flatMap { [$0.inBps, $0.outBps] }.compactMap { $0 }.max()
    }
}
