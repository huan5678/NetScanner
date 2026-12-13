import Foundation

public enum InterfaceMetric: Int, CaseIterable, Hashable, Sendable {
    case inDiscards = 13, inErrors = 14, outDiscards = 19, outErrors = 20
    var oid: OID { OID([1,3,6,1,2,1,2,2,1,UInt32(rawValue)]) }
}

public struct InterfaceHealth: Equatable, Sendable {
    public enum State: Sendable { case up, down, disabled, unknown, failed }
    public var admin: UInt64?
    public var oper: UInt64?
    public var discontinuity: UInt32?
    public var values: [InterfaceMetric: UInt64]
    public var failed: Bool
    public init(admin: UInt64? = nil, oper: UInt64? = nil, discontinuity: UInt32? = nil,
                values: [InterfaceMetric: UInt64] = [:], failed: Bool = false) {
        self.admin = admin
        self.oper = oper
        self.discontinuity = discontinuity
        self.values = values
        self.failed = failed
    }
    public var state: State {
        if failed { return .failed }
        if admin == 2 { return .disabled }
        if oper == 1 { return .up }
        if admin == 1 && (oper == 2 || oper == 7) { return .down }
        return .unknown
    }
}

public struct InterfaceEvent: Sendable, Equatable {
    public enum Kind: Sendable { case down, recovered, disabled, failed, reset, errors, discards }
    public let time: Date
    public let index: UInt32
    public let kind: Kind
    public let count: UInt64
}

public struct HealthHistory: Sendable {
    private struct Interval: Sendable {
        let start: Date
        let delta: [InterfaceMetric: UInt64]
    }
    private var intervals: [UInt32: [Interval]] = [:]
    private var lastState: [UInt32: InterfaceHealth.State] = [:]
    public private(set) var events: [InterfaceEvent] = []
    public private(set) var current: [UInt32: InterfaceHealth] = [:]
    public private(set) var totals: [UInt32: [InterfaceMetric: UInt64]] = [:]
    public private(set) var lastAttempt: Date?
    public private(set) var lastSuccess: Date?

    public init() {}

    public func needsAttention(_ i: UInt32) -> Bool {
        let state = current[i]?.state
        if state == .disabled { return false }
        return state == .failed || state == .down || totals[i]?.values.contains(where: { $0 > 0 }) == true ||
            events.contains { $0.index == i && ($0.kind == .down || $0.kind == .recovered) }
    }

    public func sum(_ i: UInt32, _ a: InterfaceMetric, _ b: InterfaceMetric) -> UInt64? {
        guard let x = totals[i]?[a], let y = totals[i]?[b] else { return nil }
        return x + y
    }

    mutating func record(_ sample: Traffic.Reading?, previous: Traffic.Reading?, at time: Date) {
        let cutoff = time.addingTimeInterval(-300)
        lastAttempt = time
        events.removeAll { $0.time < cutoff }
        totals.removeAll(keepingCapacity: true)
        if sample != nil { lastSuccess = time }
        let readings = sample?.health ?? current.mapValues { _ in InterfaceHealth(failed: true) }
        for (i, h) in readings {
            func event(_ kind: InterfaceEvent.Kind, _ count: UInt64 = 0) {
                events.append(InterfaceEvent(time: time, index: i, kind: kind, count: count))
            }
            let state = h.state
            let reset = sample?.reset(i, since: previous) == true
            if reset {
                event(.reset)
                lastState[i] = nil
                intervals[i] = nil
            }
            if state == .failed && current[i]?.state != .failed { event(.failed) }
            if let prior = lastState[i], state != prior {
                if state == .disabled { event(.disabled) }
                if prior == .up && state == .down { event(.down) }
                if prior == .down && state == .up { event(.recovered) }
            }
            if state != .failed && state != .unknown { lastState[i] = state }
            if state == .disabled { intervals[i] = nil; continue }
            intervals[i]?.removeAll { $0.start < cutoff }
            guard !reset, !h.failed, let previous, previous.t >= cutoff, time > previous.t,
                  let old = previous.health[i], !old.failed, old.state != .disabled else { continue }
            var delta: [InterfaceMetric: UInt64] = [:]
            for (metric, value) in h.values {
                if let prior = old.values[metric], value >= prior { delta[metric] = value - prior }
            }
            let errors = (delta[.inErrors] ?? 0) + (delta[.outErrors] ?? 0)
            let discards = (delta[.inDiscards] ?? 0) + (delta[.outDiscards] ?? 0)
            if errors > 0 { event(.errors, errors) }
            if discards > 0 { event(.discards, discards) }
            intervals[i, default: []].append(Interval(start: previous.t, delta: delta))
            var sums: [InterfaceMetric: UInt64] = [:]
            for interval in intervals[i] ?? [] {
                for (metric, value) in interval.delta where delta[metric] != nil {
                    sums[metric, default: 0] += value
                }
            }
            totals[i] = sums
        }
        current = readings
    }
}

extension Traffic.Reading {
    func reset(_ index: UInt32, since previous: Self?) -> Bool {
        guard let previous else { return false }
        if wide != previous.wide || t <= previous.t { return true }
        if let uptime, let prior = previous.uptime, uptime < prior { return true }
        if let old = previous.health[index]?.discontinuity, let now = health[index]?.discontinuity, old != now { return true }
        if let old = previous.health[index], let new = health[index],
           new.values.contains(where: { $0.value < (old.values[$0.key] ?? 0) }) { return true }
        guard let old = previous.counters[index], let new = counters[index] else { return false }
        // 舊設備缺少連續性資訊時，僅在接近 Counter32 上限時推定繞回。
        func dropped(_ a: UInt64, _ b: UInt64) -> Bool { b < a && (wide || a < 0xf000_0000) }
        return dropped(old.inOctets, new.inOctets) || dropped(old.outOctets, new.outOctets)
    }
}

extension Traffic {
    static let adminStatus = OID("1.3.6.1.2.1.2.2.1.7")!
    static let discontinuity = OID("1.3.6.1.2.1.31.1.1.1.19")!
    static let uptime = OID("1.3.6.1.2.1.1.3.0")!

    /// 進出速率與選用的健康欄位分開取得。舊設備拒絕擴充欄位時仍可顯示流量。
    public static func sample(_ client: SNMPClient, indexes: [UInt32], wide: Bool) throws -> Reading {
        let counters = try readCounters(client, indexes: indexes, wide: wide)
        try Task.checkCancellation()
        let t = Date()
        var ticks: UInt32?
        if case .timeTicks(let n) = try? client.get([uptime]).first?.value { ticks = n }
        let columns = [adminStatus, ifOperStatus] + InterfaceMetric.allCases.map(\.oid)
        var health: [UInt32: InterfaceHealth] = [:]
        var timedOut = false
        for start in stride(from: 0, to: indexes.count, by: 3) {
            try Task.checkCancellation()
            let group = indexes[start..<min(start + 3, indexes.count)]
            var values: [OID: SNMPValue] = [:]
            func read(_ fields: [OID]) throws {
                try Task.checkCancellation()
                let result = try client.get(group.flatMap { i in fields.map { $0.appending(i) } })
                for item in result { values[item.oid] = item.value }
            }
            if !timedOut {
                do {
                    try read(columns + [discontinuity])
                } catch SNMPError.errorStatus(2, _) {
                    // SNMPv1 只要缺一欄就會拒絕整組。
                    do { try read(columns) } catch { try? read([adminStatus, ifOperStatus]) }
                } catch SNMPError.timeout { timedOut = true }
                catch { try Task.checkCancellation() }
            }
            for i in group {
                func value(_ oid: OID) -> UInt64? { values[oid.appending(i)].flatMap(number) }
                var h = InterfaceHealth(admin: value(adminStatus), oper: value(ifOperStatus), failed: values.isEmpty)
                if case .timeTicks(let n) = values[discontinuity.appending(i)] { h.discontinuity = n }
                for field in InterfaceMetric.allCases {
                    if let n = value(field.oid), n <= UInt32.max { h.values[field] = n }
                }
                health[i] = h
            }
        }
        try Task.checkCancellation()
        return Reading(t: t, counters: counters, wide: wide, uptime: ticks, health: health)
    }
}
