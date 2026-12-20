import Foundation

/// 只保存盤點所需欄位。不複製 banner、管理網址、備註、連線設定或最愛快取。
public struct SnapshotHost: Codable, Equatable, Sendable {
    public let ip: String
    public let mac: String?
    public let name: String?
    public let alias: String?
    public let vendor: String?
    public let services: [String]

    public init(_ host: ScanHost, alias: String? = nil) {
        ip = host.ip
        mac = host.mac.flatMap(NetScan.normalizeMAC)
        name = host.name
        self.alias = alias?.isEmpty == false ? alias : nil
        vendor = host.vendor
        services = host.ports.map(\.id).sorted()
    }

    public var displayName: String { alias ?? name ?? "—" }
    public func matches(_ text: String) -> Bool {
        [ip, mac, name, alias, vendor].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

public struct ScanSnapshot: Codable, Identifiable, Sendable {
    public let id: UUID
    public let siteID: String
    public let time: Date
    public var name: String
    public let targets: Set<UInt32>
    public let ports: Set<UInt16>
    public let udp: [UInt16]
    public let favoritesOnly: Bool
    public let cancelled: Bool
    public let arpUnavailable: Bool
    public let hosts: [SnapshotHost]
    public var topology: [Wire]?
    public var addressLinks: [AddressSnapshot]?

    public init(siteID: String, name: String = "", time: Date = Date(), targets: [UInt32],
                ports: [UInt16], observed: [SnapshotHost], favoritesOnly: Bool = false,
                cancelled: Bool = false, arpUnavailable: Bool = false) {
        id = UUID()
        self.siteID = siteID
        self.name = name
        self.time = time
        // 中止時無法確定哪些未回應位址已完成檢查，僅保留有觀測紀錄的範圍。
        self.targets = cancelled ? Set(observed.compactMap { IPv4.parse($0.ip) }) : Set(targets)
        self.ports = Set(ports)
        udp = NetScan.udpPorts
        self.favoritesOnly = favoritesOnly
        self.cancelled = cancelled
        self.arpUnavailable = arpUnavailable
        hosts = observed
    }

    public var addressRanges: String {
        let ips = targets.sorted()
        guard var start = ips.first else { return "—" }
        var end = start
        var ranges: [String] = []
        func range() -> String {
            start == end ? IPv4.string(start) : "\(IPv4.string(start))–\(IPv4.string(end))"
        }
        for ip in ips.dropFirst() {
            if ip - end > 1 {
                ranges.append(range())
                start = ip
            }
            end = ip
        }
        ranges.append(range())
        return ranges.joined(separator: ", ")
    }

    public var limited: Bool { favoritesOnly || cancelled || arpUnavailable }

    public func comparable(to other: ScanSnapshot) -> Bool {
        siteID == other.siteID && !limited && !other.limited && targets == other.targets &&
            ports == other.ports && udp == other.udp
    }

    /// 先配對唯一的 MAC，避免 DHCP 交換兩個 IP 時被誤認成設備更換。
    public func differences(to other: ScanSnapshot) throws -> [SnapshotChange] {
        guard siteID == other.siteID else { throw SnapshotError.wrongSite }
        let full = comparable(to: other)
        let oldIPs = Dictionary(grouping: hosts.indices, by: { hosts[$0].ip })
        let newIPs = Dictionary(grouping: other.hosts.indices, by: { other.hosts[$0].ip })
        let oldMACs = Dictionary(grouping: hosts.indices, by: { hosts[$0].mac })
        let newMACs = Dictionary(grouping: other.hosts.indices, by: { other.hosts[$0].mac })
        func ambiguous(_ h: SnapshotHost) -> Bool {
            if oldIPs[h.ip, default: []].count > 1 || newIPs[h.ip, default: []].count > 1 { return true }
            return h.mac != nil && (oldMACs[h.mac, default: []].count > 1 || newMACs[h.mac, default: []].count > 1)
        }
        var used = Set<Int>(), matched = Set<Int>()
        var changes: [SnapshotChange] = []
        for (i, h) in hosts.enumerated() {
            guard let mac = h.mac, !ambiguous(h), let j = newMACs[mac]?.first else { continue }
            let next = other.hosts[j]
            guard !ambiguous(next) else { continue }
            used.insert(j)
            matched.insert(i)
            if h.ip != next.ip {
                changes.append(.init(.moved, h, next))
            } else if h != next {
                let uncertain = !full && h.name == next.name && h.alias == next.alias && h.vendor == next.vendor
                changes.append(.init(uncertain ? .uncertain : .changed, h, next))
            }
        }
        for (i, h) in hosts.enumerated() where !matched.contains(i) {
            if let j = newIPs[h.ip]?.first, !used.contains(j), !ambiguous(h), !ambiguous(other.hosts[j]) {
                used.insert(j)
                changes.append(.init(.uncertain, h, other.hosts[j]))
            } else {
                let certain = full && !ambiguous(h) && h.mac != nil && newIPs[h.ip] == nil
                changes.append(.init(certain ? .missing : .uncertain, h, nil))
            }
        }
        for (j, h) in other.hosts.enumerated() where !used.contains(j) {
            let certain = full && !ambiguous(h) && h.mac != nil && oldIPs[h.ip] == nil
            changes.append(.init(certain ? .added : .uncertain, nil, h))
        }
        return changes
    }

    public func history(of host: SnapshotHost, byIP: Bool, in snapshots: [ScanSnapshot]) -> [SnapshotSighting] {
        snapshots.filter { $0.siteID == siteID }.sorted { $0.time < $1.time }.flatMap { snapshot in
            snapshot.hosts.compactMap { item in
                guard byIP ? item.ip == host.ip : (host.mac != nil && item.mac == host.mac) else { return nil }
                return SnapshotSighting(time: snapshot.time, name: snapshot.name, host: item)
            }
        }
    }
}

public struct SnapshotSighting: Sendable {
    public let time: Date
    public let name: String
    public let host: SnapshotHost
}

public struct SnapshotChange: Sendable {
    public enum Kind: CaseIterable, Sendable {
        case added, missing, moved, changed, uncertain
        public var title: String {
            switch self {
            case .added: String(localized: "新增")
            case .missing: String(localized: "未再出現")
            case .moved: String(localized: "IP 變更")
            case .changed: String(localized: "資料變更")
            case .uncertain: String(localized: "無法判定")
            }
        }
    }

    public let kind: Kind
    public let before: SnapshotHost?
    public let after: SnapshotHost?

    init(_ kind: Kind, _ before: SnapshotHost?, _ after: SnapshotHost?) {
        self.kind = kind
        self.before = before
        self.after = after
    }

    public func matches(_ query: String, kind filter: Kind?) -> Bool {
        (filter == nil || filter == kind) &&
        (query.isEmpty || before?.matches(query) == true || after?.matches(query) == true)
    }

    public var csv: [String] {
        func values(_ item: SnapshotHost?) -> [String] {
            [item?.ip, item?.mac, item?.name, item?.alias, item?.vendor, item?.services.joined(separator: " ")]
                .map { value in
                    let text = value ?? ""
                    // 來自設備的名稱在試算表中只應作為文字。
                    if let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first,
                       "=+-@".contains(first) { return "'" + text }
                    return text
                }
        }
        return [kind.title] + values(before) + values(after)
    }
}

public enum SnapshotError: LocalizedError {
    case wrongSite, invalidName
    public var errorDescription: String? {
        switch self {
        case .wrongSite: String(localized: "無法跨案場比對快照。")
        case .invalidName: String(localized: "請輸入快照名稱。")
        }
    }
}

public actor SnapshotArchive {
    private let folder: URL
    private let siteID: String

    public init(siteID: String, base: URL) {
        self.siteID = siteID
        folder = base.appendingPathComponent(Data(siteID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_"))
    }

    public func save(_ snapshot: ScanSnapshot) throws {
        guard snapshot.siteID == siteID else { throw SnapshotError.wrongSite }
        guard !snapshot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SnapshotError.invalidName }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(snapshot.id.uuidString + ".json")
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
    }

    public func load() throws -> [ScanSnapshot] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "json" }.map { file in
            let snapshot = try JSONDecoder().decode(ScanSnapshot.self, from: Data(contentsOf: file))
            guard snapshot.siteID == siteID else { throw SnapshotError.wrongSite }
            return snapshot
        }.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
    }
}
