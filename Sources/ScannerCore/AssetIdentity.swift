import Foundation
import Darwin
import Observation

/// A link-local address belongs to an interface. Interface names remain portable to offline archives.
public struct DeviceAddress: Hashable, Sendable, Codable, CustomStringConvertible {
    public enum Family: String, Codable, Sendable { case v4, v6 }
    public let family: Family
    public let literal: String
    public let scope: String?
    public var description: String { literal + (scope.map { "%" + $0 } ?? "") }
    public var linkLocal: Bool { family == .v6 && literal.hasPrefix("fe") && "89ab".contains(literal.dropFirst(2).first ?? " ") }

    public init?(_ text: String) {
        guard !text.utf8.contains(0), text.utf8.count <= 128 else { return nil }
        if let n = IPv4.parse(text), IPv4.string(n) == text {
            family = .v4
            literal = text
            scope = nil
            return
        }
        let parts = text.split(separator: "%", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        var bytes = in6_addr()
        guard inet_pton(AF_INET6, String(parts[0]), &bytes) == 1 else { return nil }
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &bytes, &output, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        family = .v6
        literal = output.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        if parts.count == 2 {
            guard (1...32).contains(parts[1].utf8.count),
                  parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
            scope = String(parts[1])
        } else { scope = nil }
        guard !linkLocal || scope != nil else { return nil }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = DeviceAddress(text) else { throw CocoaError(.fileReadCorruptFile) }
        self = parsed
    }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }
}

public enum AssetSource: String, Codable, Sendable {
    case snapshot, favorite, inspection, manual, inventory
    public var title: String {
        switch self {
        case .snapshot: String(localized: "掃描快照")
        case .favorite: String(localized: "我的最愛")
        case .inspection: String(localized: "巡檢專案")
        case .manual: String(localized: "人工確認")
        case .inventory: String(localized: "設備資料")
        }
    }
}

public struct AssetEvidence: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let source: AssetSource
    public let sourceID: String
    public let address: DeviceAddress
    public let mac: String?
    public let adapter: String
    public let observed: Date
    public let name: String
    public let assetNumber: String

    public init(source: AssetSource, sourceID: String, address: DeviceAddress, mac: String? = nil,
                adapter: String = "", observed: Date, name: String = "", assetNumber: String = "") {
        id = UUID()
        self.source = source
        self.sourceID = sourceID
        self.address = address
        self.mac = mac.flatMap(NetScan.normalizeMAC)
        self.adapter = adapter
        self.observed = observed
        self.name = name
        self.assetNumber = assetNumber
    }

    var key: String { source.rawValue + ":" + sourceID }
    public static func reliable(_ mac: String?) -> Bool {
        guard let mac, let octet = UInt8(mac.prefix(2), radix: 16), octet & 3 == 0 else { return false }
        return mac != "00:00:00:00:00:00"
    }
}

public struct AssetLink: Codable, Equatable, Sendable, Identifiable {
    public let evidence: AssetEvidence
    public var id: UUID { evidence.id }
    public fileprivate(set) var owner: UUID
    public fileprivate(set) var confirmed: Date?
    public internal(set) var replacedBy: UUID?
    public var candidate: Bool { confirmed == nil }
}

public struct Asset: Identifiable, Sendable {
    public let id: UUID
    public let links: [AssetLink]
    public var name: String {
        links.lazy.map(\.evidence.name).first { !$0.isEmpty && $0 != "—" } ?? links.first?.evidence.address.description ?? "—"
    }
    public var number: String { links.lazy.map(\.evidence.assetNumber).first { !$0.isEmpty } ?? "" }
    public var candidate: Bool { links.contains(where: \.candidate) }
    public var addresses: [DeviceAddress] {
        var seen = Set<DeviceAddress>()
        return links.map(\.evidence.address).filter { seen.insert($0).inserted }
    }
}

public enum ExpectedStatus: String, CaseIterable, Sendable {
    case matched, changed, notSeen, unregistered, uncertain
    public var title: String {
        switch self {
        case .matched: String(localized: "符合")
        case .changed: String(localized: "變更")
        case .notSeen: String(localized: "未觀測")
        case .unregistered: String(localized: "未登錄")
        case .uncertain: String(localized: "無法判斷")
        }
    }
}

public struct ExpectedAsset: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let number: String
    public let address: DeviceAddress
    public let mac: String?
    public init(number: String, address: DeviceAddress, mac: String?) {
        id = UUID()
        self.number = number
        self.address = address
        self.mac = mac
    }
    public static func parse(_ text: String, site: Site) throws -> [Self] {
        let rows = try SiteCSV.read(text, header: ["site","asset","ip","mac"])
        var seen: Set<String> = []
        return try rows.map { row in
            guard row.count == 4, row[0] == site.id || row[0] == site.name,
                  let address = DeviceAddress(row[2]), !row[1].isEmpty,
                  row[3].isEmpty || NetScan.normalizeMAC(row[3]) != nil,
                  seen.insert(row[1] + "|" + address.description).inserted else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return Self(number: row[1], address: address, mac: NetScan.normalizeMAC(row[3]))
        }
    }
}

public struct ExpectedDifference: Identifiable, Sendable {
    public let expected: ExpectedAsset?
    public let actual: AssetLink?
    public let status: ExpectedStatus
    public var id: UUID { expected?.id ?? actual!.id }
}

public struct AssetLedger: Codable, Equatable, Sendable {
    public let siteID: String
    public private(set) var links: [AssetLink] = []
    public var expected: [ExpectedAsset] = []
    private struct Move: Codable, Equatable, Sendable {
        let originals: [AssetLink]
        let time: Date
        var inserted: UUID?
    }
    private var changes: [Move] = []
    public var canUndo: Bool { !changes.isEmpty }
    public init(siteID: String) { self.siteID = siteID }

    public var assets: [Asset] {
        Dictionary(grouping: links, by: \.owner).map { key, links in
            Asset(id: key, links: links.sorted { $0.evidence.observed > $1.evidence.observed })
        }.sorted { a,b in a.name == b.name ? a.id.uuidString < b.id.uuidString : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    /// Each batch is one observation source. Never infer a physical device from an IP, label or vendor.
    public mutating func ingest(_ observations: [AssetEvidence], siteID: String) throws {
        guard self.siteID == siteID else { throw SnapshotError.wrongSite }
        var seen = Set(links.map(\.evidence.key))
        let counts = Dictionary(grouping: observations.compactMap(\.mac), by: { $0 }).mapValues(\.count)
        var owners = [String: Set<UUID>]()
        var numbers = [UUID: Set<String>]()
        for link in links {
            if let mac = link.evidence.mac { owners[mac, default: []].insert(link.owner) }
            if !link.evidence.assetNumber.isEmpty { numbers[link.owner, default: []].insert(link.evidence.assetNumber) }
        }
        for e in observations where seen.insert(e.key).inserted {
            var owner = UUID()
            var confirmed: Date?
            if let mac = e.mac, AssetEvidence.reliable(mac), counts[mac] == 1 {
                let candidates = owners[mac] ?? []
                if candidates.isEmpty { confirmed = e.observed }
                else if candidates.count == 1, let stable = candidates.first,
                        e.assetNumber.isEmpty || numbers[stable, default: []].isEmpty || numbers[stable] == [e.assetNumber] {
                    owner = stable
                    confirmed = e.observed
                }
            }
            links.append(.init(evidence: e, owner: owner, confirmed: confirmed))
        }
    }

    public mutating func observe(_ snapshot: ScanSnapshot) throws {
        let records: [AssetEvidence] = snapshot.hosts.enumerated().compactMap { n, host in
            guard let address = DeviceAddress(host.ip) else { return nil }
            return AssetEvidence(source: .snapshot, sourceID: snapshot.id.uuidString + "/\(n)",
                                 address: address, mac: host.mac, observed: snapshot.time, name: host.displayName)
        }
        try ingest(records, siteID: snapshot.siteID)
    }

    public mutating func move(_ ids: Set<UUID>, to existing: UUID?, at time: Date = Date()) throws {
        let originals = links.filter { ids.contains($0.id) }
        guard !ids.isEmpty, originals.count == ids.count,
              existing == nil || links.contains(where: { $0.owner == existing }) else { throw CocoaError(.fileReadUnknown) }
        let target = existing ?? UUID()
        changes.append(.init(originals: originals, time: time))
        for i in links.indices where ids.contains(links[i].id) {
            links[i].owner = target
            links[i].confirmed = time
        }
    }

    @discardableResult public mutating func addManual(name: String, address: DeviceAddress, at time: Date = Date()) throws -> UUID {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, address.singleTarget else { throw CocoaError(.fileReadCorruptFile) }
        let id = UUID()
        let e = AssetEvidence(source: .manual, sourceID: UUID().uuidString, address:address,
                              adapter:address.scope ?? "", observed:time,name:name)
        links.append(AssetLink(evidence:e,owner:id,confirmed:time))
        return id
    }

    public mutating func associate(_ evidence: AssetEvidence, with owner: UUID, replacing old: UUID? = nil) throws {
        guard evidence.source == .manual, links.contains(where: { $0.owner == owner }),
              !links.contains(where: { $0.evidence.key == evidence.key }) else { throw CocoaError(.fileReadUnknown) }
        var previous = [AssetLink]()
        if let old {
            guard let i = links.firstIndex(where: { $0.id == old && $0.owner == owner && $0.replacedBy == nil }),
                  links[i].evidence.address.family == .v6, evidence.address.family == .v6,
                  links[i].evidence.address != evidence.address else { throw CocoaError(.fileReadUnknown) }
            previous = [links[i]]
            links[i].replacedBy = evidence.id
        }
        changes.append(.init(originals: previous, time: evidence.observed, inserted: evidence.id))
        links.append(.init(evidence: evidence, owner: owner, confirmed: evidence.observed))
    }

    public mutating func undo() {
        guard let change = changes.popLast() else { return }
        if let inserted = change.inserted { links.removeAll { $0.id == inserted } }
        let old = Dictionary(uniqueKeysWithValues: change.originals.map { ($0.id,$0) })
        for i in links.indices {
            if let original = old[links[i].id] { links[i] = original }
        }
    }

    public func differences(_ design: [ExpectedAsset], snapshot: ScanSnapshot?) -> [ExpectedDifference] {
        guard let snapshot, snapshot.siteID == siteID else {
            return design.map { .init(expected: $0, actual: nil, status: .uncertain) }
        }
        let actual = links.filter { $0.evidence.source == .snapshot && $0.evidence.sourceID.hasPrefix(snapshot.id.uuidString + "/") }
        let numbers = Dictionary(grouping: links.filter { !$0.evidence.assetNumber.isEmpty }, by: \.evidence.assetNumber)
        let byMAC = Dictionary(grouping: actual, by: \.evidence.mac)
        let byIP = Dictionary(grouping: actual, by: \.evidence.address)
        let byOwner = Dictionary(grouping: actual, by: \.owner)
        var seen = Set<UUID>()
        var result = [ExpectedDifference]()
        for row in design {
            let owners = Set((numbers[row.number] ?? []).map(\.owner))
            let candidates = row.mac.map { byMAC[$0] ?? [] } ?? owners.flatMap { byOwner[$0] ?? [] }
            var status = ExpectedStatus.uncertain
            var match = candidates.first
            if candidates.count == 1, let found = match, !found.candidate,
               owners.isEmpty || owners == [found.owner] {
                status = row.address == found.evidence.address ? .matched : .changed
                if (byIP[found.evidence.address]?.count ?? 0) > 1 { status = .uncertain }
            } else if candidates.isEmpty {
                let atAddress = byIP[row.address] ?? []
                match = atAddress.first
                if atAddress.isEmpty, !snapshot.limited, let ip = IPv4.parse(row.address.literal), snapshot.targets.contains(ip) {
                    status = .notSeen
                } else if atAddress.count == 1, let mac = row.mac, AssetEvidence.reliable(mac),
                          AssetEvidence.reliable(match?.evidence.mac), match?.evidence.mac != mac {
                    status = .changed
                }
            }
            if let match { seen.insert(match.id) }
            result.append(.init(expected: row, actual: match, status: status))
        }
        for observed in actual where !seen.contains(observed.id) {
            result.append(.init(expected: nil, actual: observed, status: observed.candidate ? .uncertain : .unregistered))
        }
        return result
    }
}

@MainActor @Observable public final class AssetBook {
    public private(set) var ledger: AssetLedger
    public var error = ""
    private let file: SiteFile<AssetLedger>
    private var blocked = false

    public init(site: Site, base: URL) {
        file = SiteFile(base: base, siteID: site.id, name: "assets")
        ledger = AssetLedger(siteID: site.id)
        do {
            if let loaded = try file.load() {
                guard loaded.siteID == site.id else { throw SnapshotError.wrongSite }
                ledger = loaded
            }
        } catch { self.error = error.localizedDescription; blocked = true }
    }

    public func change(_ operation: (inout AssetLedger) throws -> Void) {
        guard !blocked else { return }
        var next = ledger
        do {
            try operation(&next)
            guard next.siteID == ledger.siteID else { throw SnapshotError.wrongSite }
            if next != ledger { try file.save(next); ledger = next }
            error = ""
        } catch { self.error = error.localizedDescription }
    }
}
