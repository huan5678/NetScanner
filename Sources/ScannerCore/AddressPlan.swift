import Foundation

/// Arithmetic only. Even /0 is represented by two bounds and never expanded to individual hosts.
public struct IPv4Subnet: Equatable, Sendable {
    public let network: UInt32
    public let prefix: Int
    public let mask: UInt32
    public var last: UInt32 { network | ~mask }
    public var total: UInt64 { UInt64(last)-UInt64(network)+1 }
    public var hosts: ClosedRange<UInt32> { prefix >= 31 ? network...last : (network+1)...(last-1) }
    public var capacity: UInt64 { prefix >= 31 ? total : total-2 }
    public var cidr: String { IPv4.string(network) + "/\(prefix)" }
    public var pages: Int { Int((total+255)/256) }

    public init?(_ text: String) {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 2, let ip = IPv4.parse(fields[0]) else { return nil }
        if let n = Int(fields[1]), (0...32).contains(n) { prefix = n }
        else if let bits = IPv4.parse(fields[1]), (~bits & (~bits &+ 1)) == 0 { prefix = bits.nonzeroBitCount }
        else { return nil }
        mask = prefix == 0 ? 0 : UInt32.max << (32-prefix)
        network = ip & mask
    }

    public func page(_ n: Int) -> [UInt32] {
        guard n >= 0 && n < pages else { return [] }
        let start = UInt64(network) + UInt64(n)*256
        return (start...min(start+255,UInt64(last))).map { UInt32($0) }
    }
}

public struct AddressReservation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let first: UInt32
    public let last: UInt32
    public let dhcp: Bool
    public let purpose: String
    public var range: ClosedRange<UInt32> { first...last }
    public var count: UInt64 { UInt64(last)-UInt64(first)+1 }
    public init?(first: String, last: String, dhcp: Bool, purpose: String) {
        guard let a = IPv4.parse(first), let b = IPv4.parse(last), a <= b, purpose.count <= 240 else { return nil }
        self.first = a
        self.last = b
        self.dhcp = dhcp
        self.purpose = purpose
        id = UUID()
    }
}

public struct AddressPlan: Codable, Equatable, Sendable {
    public var ranges: [AddressReservation] = []
    public var baseline: UUID?
    public var retention = 30
    public init() {}
    public static let header = ["site","cidr","first","last","type","purpose"]

    public func validate(_ subnet: IPv4Subnet) throws {
        var previous: UInt32?
        for r in ranges.sorted(by: { $0.first < $1.first }) {
            guard r.first <= r.last && subnet.hosts.contains(r.first) && subnet.hosts.contains(r.last) else {
                throw ModbusError.invalid(String(localized: "超出可配置範圍"))
            }
            if let previous, previous >= r.first { throw ModbusError.invalid(String(localized: "保留範圍重疊")) }
            previous = r.last
        }
    }

    public func export(site: Site, subnet: IPv4Subnet) -> [[String]] {
        [Self.header] + ranges.map { [site.id, subnet.cidr, IPv4.string($0.first), IPv4.string($0.last),
                                      $0.dhcp ? "DHCP" : "reserved", $0.purpose] }
    }

    public struct Preview: Identifiable, Sendable {
        public let id: Int
        public let description: String
        public var item: AddressReservation?
        public var problem: String?
    }

    /// A preview is inert. Duplicate and overlapping rows cannot silently overwrite the plan.
    public static func review(_ text: String, site: Site, subnet: IPv4Subnet) throws -> [Preview] {
        let rows = try SiteCSV.read(text, header: header)
        var result: [Preview] = []
        for (i,f) in rows.enumerated() {
            var row = Preview(id: i+2, description: f.joined(separator: " · "))
            if f.count != 6 || !["DHCP","reserved"].contains(f[4]) { row.problem = String(localized: "資料無效") }
            else if f[0] != site.id && f[0] != site.name { row.problem = String(localized: "其他案場") }
            else if IPv4Subnet(f[1]) != subnet { row.problem = String(localized: "其他網段") }
            else if let item = AddressReservation(first: f[2], last: f[3], dhcp: f[4] == "DHCP", purpose: f[5]),
                    subnet.hosts.contains(item.first), subnet.hosts.contains(item.last) { row.item = item }
            else { row.problem = String(localized: "超出可配置範圍") }
            result.append(row)
        }
        var previous: Int?
        for i in result.indices.filter({ result[$0].item != nil }).sorted(by: { result[$0].item!.first < result[$1].item!.first }) {
            guard let p = previous else { previous = i; continue }
            if result[p].item!.last >= result[i].item!.first {
                result[p].problem = String(localized: "保留範圍重疊")
                result[i].problem = result[p].problem
            }
            if result[p].item!.last < result[i].item!.last { previous = i }
        }
        return result
    }
}

public enum AddressState: String, CaseIterable, Sendable {
    case observed, reserved, historical, unknown, conflict, special
    public var title: String {
        switch self {
        case .observed: String(localized: "已觀測")
        case .reserved: String(localized: "已保留")
        case .historical: String(localized: "曾使用待確認")
        case .unknown: String(localized: "未知")
        case .conflict: String(localized: "疑似衝突")
        case .special: String(localized: "特殊用途")
        }
    }
}

public struct IPInventory: Sendable {
    public struct Observation: Sendable {
        public let snapshot: UUID
        public let time: Date
        public let host: SnapshotHost
        public let comparable: Bool
    }
    public let subnet: IPv4Subnet
    public let plan: AddressPlan
    public let reference: ScanSnapshot?
    public let choices: [ScanSnapshot]
    public let baseline: ScanSnapshot?
    public let excluded: Int
    public let configured: UInt64
    public let observed: Set<UInt32>
    public let stale: Bool
    public let history: [UInt32: [Observation]]
    public let conflicts: Set<UInt32>
    public let design: Set<UInt32>

    public init(subnet: IPv4Subnet, plan: AddressPlan, siteID: String, snapshots: [ScanSnapshot],
                expected: [ExpectedAsset], now: Date = Date()) {
        self.subnet = subnet
        self.plan = plan
        let local = snapshots.filter { $0.siteID == siteID }.sorted { $0.time < $1.time }
        let full = local.filter { s in
            !s.limited && UInt64(s.targets.count) == subnet.capacity && s.targets.allSatisfy(subnet.hosts.contains)
        }
        choices = full
        let ref = full.first { $0.id == plan.baseline } ?? full.first
        reference = ref
        let matching = full.filter { s in ref.map { s.comparable(to: $0) } ?? false }
        let latest = matching.last
        baseline = latest
        excluded = local.count - matching.count
        stale = latest.map { now.timeIntervalSince($0.time) > Double(plan.retention)*86400 || $0.time > now } ?? true
        let accepted = Set(matching.map(\.id))
        var byIP: [UInt32: [Observation]] = [:]
        var overlap = Set<UInt32>()
        var macs: [UInt32: (Date,String)] = [:]
        for snap in local {
            let valid = accepted.contains(snap.id)
            for host in snap.hosts {
                guard let ip = IPv4.parse(host.ip), subnet.hosts.contains(ip) else { continue }
                byIP[ip,default: []].append(Observation(snapshot: snap.id, time: snap.time, host: host, comparable: valid))
                if valid, let mac = host.mac {
                    if let (when,other) = macs[ip], when == snap.time, other != mac { overlap.insert(ip) }
                    macs[ip] = (snap.time,mac)
                }
            }
        }
        history = byIP
        conflicts = overlap
        observed = Set((latest?.hosts ?? []).compactMap { IPv4.parse($0.ip) }.filter(subnet.hosts.contains))
        let planned = Set(expected.compactMap { IPv4.parse($0.address.literal) }.filter(subnet.hosts.contains))
        design = planned
        let extra = planned.filter { ip in !plan.ranges.contains { $0.range.contains(ip) } }
        configured = plan.ranges.reduce(UInt64(extra.count)) { $0 + $1.count }
    }

    public func state(_ ip: UInt32) -> AddressState {
        guard subnet.hosts.contains(ip), ip >> 24 != 0, ip >> 24 != 127, ip >> 24 < 224 else { return .special }
        if conflicts.contains(ip) { return .conflict }
        if design.contains(ip) || plan.ranges.contains(where: { $0.range.contains(ip) }) { return .reserved }
        if observed.contains(ip) && !stale { return .observed }
        return history[ip] == nil ? .unknown : .historical
    }
}
