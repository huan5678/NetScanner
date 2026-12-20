import Foundation

extension SNMPValue {
    public var metricValue: Double? {
        switch self {
        case .integer(let n): Double(n)
        case .counter32(let n), .gauge32(let n), .timeTicks(let n): Double(n)
        case .counter64(let n): Double(n)
        default: nil
        }
    }
    fileprivate var counter: UInt64? {
        switch self {
        case .integer(let n) where n >= 0: UInt64(n)
        case .counter32(let n), .gauge32(let n), .timeTicks(let n): UInt64(n)
        case .counter64(let n): n
        default: nil
        }
    }
}

/// Only values already visible on an authorized device are eligible for monitoring.
public struct MetricCatalog: Sendable {
    static let ifName = OID("1.3.6.1.2.1.31.1.1.1.1")!
    static let ifTable = OID("1.3.6.1.2.1.2.2.1")!
    static let ifXTable = OID("1.3.6.1.2.1.31.1.1.1")!
    public static let uptime = OID("1.3.6.1.2.1.1.3.0")!
    public let values: [OID: SNMPValue]
    public let model: OID?
    private let byName: [String: [UInt32]]

    public init(_ rows: [SNMPVarBind]) {
        var unique: [OID: SNMPValue] = [:]
        var repeated = Set<OID>()
        for row in rows {
            if unique.updateValue(row.value, forKey: row.oid) != nil { repeated.insert(row.oid) }
        }
        for oid in repeated { unique[oid] = nil }
        values = unique
        if case .oid(let model) = unique[OID("1.3.6.1.2.1.1.2.0")!] { self.model = model }
        else { model = nil }
        var index: [String: [UInt32]] = [:]
        for (oid,value) in unique where Self.ifName.isPrefix(of: oid) && oid.parts.count == Self.ifName.parts.count + 1 {
            guard case .octets = value, !value.display.isEmpty, value.display.count <= 128, let i = oid.parts.last else { continue }
            index[value.display,default: []].append(i)
        }
        byName = index
    }

    public func definition(_ oid: OID, name: String) -> DeviceMetric? {
        guard let value = values[oid], value.metricValue != nil, let index = oid.parts.last else { return nil }
        let isInterface = [Self.ifTable,Self.ifXTable].contains { $0.isPrefix(of: oid) && oid.parts.count == $0.parts.count + 2 }
        var key: String?
        if isInterface {
            guard let identity = values[Self.ifName.appending(index)]?.display, byName[identity] == [index] else { return nil }
            key = identity
        } else if index != 0 { return nil }
        return DeviceMetric(name: name, oid: oid, type: value.typeName, identity: key)
    }

    public func resolve(_ definition: DeviceMetric) -> MetricBinding? {
        var oid = definition.oid
        var identity: OID?
        if let name = definition.identity {
            guard let indices = byName[name], indices.count == 1, !oid.parts.isEmpty else { return nil }
            oid.parts[oid.parts.count-1] = indices[0]
            identity = Self.ifName.appending(indices[0])
        }
        guard let match = self.definition(oid, name: definition.name), match.type == definition.type,
              match.identity == definition.identity else { return nil }
        return MetricBinding(oid: oid, identityOID: identity, name: definition.identity, type: definition.type)
    }
}

public struct MetricBinding: Sendable {
    public let oid: OID
    public let identityOID: OID?
    public let name: String?
    public let type: String
    public var fields: [OID] { [oid] + (identityOID.map { [$0] } ?? []) }

    public func checked(_ values: [OID:SNMPValue]) -> SNMPValue? {
        if let key = identityOID {
            guard case .octets = values[key], values[key]?.display == name else { return nil }
        }
        guard let value = values[oid], value.typeName == type else { return nil }
        return value
    }
}

public enum MetricMode: String, CaseIterable, Codable, Sendable {
    case gauge, delta, rate
    public var title: String {
        switch self {
        case .gauge: String(localized: "瞬時值")
        case .delta: String(localized: "增量")
        case .rate: String(localized: "每秒速率")
        }
    }
}

public enum PowerRole: String, CaseIterable, Codable, Sendable {
    case none, budget, portConsumption
    public var title: String {
        switch self {
        case .none: String(localized: "一般")
        case .budget: String(localized: "供電預算")
        case .portConsumption: String(localized: "埠實測用電")
        }
    }
}

public struct DeviceMetric: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public let oid: OID
    public let type: String
    public let identity: String?
    public var mode = MetricMode.gauge
    public var scale = 1.0
    public var offset = 0.0
    public var unit = ""
    public var limit: Double?
    public var power = PowerRole.none
    public var group: UInt32 = 1
    public var port: UInt32 = 1

    public var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 128 &&
        unit.count <= 32 && scale.isFinite && offset.isFinite && limit?.isFinite != false &&
        (power == .none || (unit == "W" && mode == .gauge && group > 0 && port > 0))
    }
}

public struct MetricTemplate: Codable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let model: OID?
    public let definitions: [DeviceMetric]
    public init(name: String, model: OID?, definitions: [DeviceMetric]) {
        id = UUID()
        self.name = name
        self.model = model
        self.definitions = definitions
    }

    public func verified(in catalog: MetricCatalog, confirmedModel: Bool) -> [DeviceMetric]? {
        if let model, let current = catalog.model, current != model { return nil }
        guard (model != nil && model == catalog.model) || confirmedModel,
              !definitions.isEmpty, definitions.allSatisfy({ $0.valid && catalog.resolve($0) != nil }) else { return nil }
        return definitions.map { original in var copy = original; copy.id = UUID(); return copy }
    }
}

public struct MetricStore: Codable, Sendable {
    public var devices: [String:[DeviceMetric]] = [:]
    public var templates: [MetricTemplate] = []
    public init() {}
}

public struct MetricPoint: Sendable, Equatable {
    public let time: Date
    public let value: Double?
    public let alert: Bool
}

public struct MetricSeries: Sendable {
    public private(set) var points: [MetricPoint] = []
    public private(set) var breached = false
    private var previous: (time: Date, value: UInt64, uptime: UInt32?)?
    private var notified = false
    public init() {}

    public mutating func interrupt() { previous = nil }

    @discardableResult public mutating func record(_ value: SNMPValue?, at time: Date, definition: DeviceMetric,
                                                  interval: Double, uptime: UInt32? = nil, muted: Bool = false) -> Bool {
        guard points.last.map({ $0.time < time }) ?? true else { return false }
        let raw = value?.typeName == definition.type ? value : nil
        var result: Double?
        if definition.mode == .gauge {
            result = raw?.metricValue
        } else if let current = raw?.counter {
            if let before = previous {
                let dt = time.timeIntervalSince(before.time)
                let continuous = (before.uptime == nil && uptime == nil) ||
                    (before.uptime != nil && uptime != nil && uptime! >= before.uptime!)
                if dt > 0, dt <= interval*1.5, current >= before.value, continuous {
                    // Subtract before converting so counters over 2^53 retain small deltas.
                    let difference = Double(current - before.value)
                    result = definition.mode == .rate ? difference/dt : difference
                }
            }
            previous = (time,current,uptime)
        } else { previous = nil }
        let scaled = result.map { $0 * definition.scale + definition.offset }
        let valid = scaled.flatMap { $0.isFinite ? $0 : nil }
        breached = valid.map { $0 > (definition.limit ?? .infinity) } ?? false
        if valid != nil && !breached { notified = false }
        let send = breached && !notified && !muted
        if send { notified = true }
        points.append(.init(time: time, value: valid, alert: send))
        if points.count > 600 { points.removeFirst(points.count-600) }
        return send
    }
}

/// RFC 3621 POWER-ETHERNET-MIB. Nominal watts are not a configured power budget.
public struct PowerSummary: Sendable {
    public struct Port: Identifiable, Sendable {
        public let group: UInt32
        public let number: UInt32
        public var status: UInt32?
        public var watts: Double?
        public var id: String { "\(group)/\(number)" }
        public var title: String {
            switch status {
            case 1: String(localized: "停用")
            case 2: String(localized: "偵測中")
            case 3: String(localized: "供電中")
            case 4, 6: String(localized: "供電異常")
            case 5: String(localized: "測試中")
            default: String(localized: "未知")
            }
        }
    }
    public struct Group: Identifiable, Sendable {
        public let id: UInt32
        public var nominal: Double?
        public var budget: Double?
        public var usage: Double?
        public var ports: [UInt32:Port] = [:]
    }
    public private(set) var groups: [UInt32:Group] = [:]
    public let time: Date
    public init(catalog: MetricCatalog, time: Date, verified: [(DeviceMetric,Double)] = []) {
        self.time = time
        let main = OID("1.3.6.1.2.1.105.1.3.1.1")!
        let status = OID("1.3.6.1.2.1.105.1.1.1.6")!
        for (oid,value) in catalog.values {
            guard let n = value.metricValue, n >= 0 else { continue }
            let suffix = oid.parts.suffix(2)
            guard suffix.count == 2 else { continue }
            let a = suffix.first!, b = suffix.last!
            if main.isPrefix(of: oid), oid.parts.count == main.parts.count+2, (a == 2 || a == 4) {
                if a == 2 { groups[b,default: Group(id: b)].nominal = n }
                else { groups[b,default: Group(id: b)].usage = n }
            } else if status.isPrefix(of: oid), oid.parts.count == status.parts.count+2, let state = UInt32(exactly: n) {
                groups[a,default: Group(id: a)].ports[b] = Port(group: a, number: b, status: state)
            }
        }
        for (metric,watts) in verified where metric.valid && watts >= 0 && watts.isFinite {
            let g = metric.group, p = metric.port
            switch metric.power {
            case .none: break
            case .budget: groups[g,default: Group(id:g)].budget = watts
            case .portConsumption:
                groups[g,default: Group(id:g)].ports[p,default: Port(group:g, number:p)].watts = watts
            }
        }
    }
}
