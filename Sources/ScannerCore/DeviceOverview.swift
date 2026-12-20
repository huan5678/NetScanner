import Foundation

/// Measurements keep their sampling conditions. A historical success must not become a fresh pass.
public struct FieldMeasurement: Sendable, Equatable, Codable {
    public enum Quality: String, Codable, Sendable {
        case measured, offline, missing, unmonitored, expired, simulated
        public var title: String {
            switch self {
            case .measured: String(localized: "實測")
            case .offline: String(localized: "失聯")
            case .missing: String(localized: "缺資料")
            case .unmonitored: String(localized: "未監測")
            case .expired: String(localized: "過期")
            case .simulated: String(localized: "模擬")
            }
        }
    }

    public let source: String
    public let time: Date?
    public let value: Double?
    public let unit: String
    public let conditions: String
    public let quality: Quality
    public let validUntil: Date?

    public init(source: String, time: Date?, value: Double?, unit: String, conditions: String,
                quality: Quality, interval: TimeInterval?, cycles: Int = 3) {
        self.source = source
        self.time = time
        self.unit = unit
        self.conditions = conditions
        self.value = value?.isFinite == true ? value : nil
        self.quality = quality == .measured && (self.value == nil || time == nil) ? .missing : quality
        if let interval, interval.isFinite, interval > 0, interval < 31_536_000, (1...100).contains(cycles) {
            validUntil = time?.addingTimeInterval(Double(cycles) * interval)
        } else { validUntil = nil }
    }

    public func status(at date: Date) -> Quality {
        guard quality == .measured || quality == .offline else { return quality }
        guard let time, time <= date else { return .missing }
        guard let validUntil, date < validUntil else { return .expired }
        return quality
    }

    public func usable(at date: Date) -> Bool { status(at: date) == .measured }
}

/// IP-only series have no permanent identity. Withhold them on ambiguity and before the
/// earliest confirmed association. Projects use the immutable project/device reference.
public struct DeviceContext: Sendable {
    public let asset: Asset
    public let siteID: String
    public let addresses: [DeviceAddress:Date]
    private let inspections: Set<String>

    public init?(id: UUID, ledger: AssetLedger, siteID: String) {
        guard siteID == ledger.siteID, let asset = ledger.assets.first(where: { $0.id == id }) else { return nil }
        self.asset = asset
        self.siteID = siteID
        let active = asset.links.filter { !$0.candidate && $0.replacedBy == nil }
        let conflicts = Set(ledger.links.lazy.filter { $0.owner != id && $0.evidence.source != .inspection }
            .map(\.evidence.address))
        var safe: [DeviceAddress: Date] = [:]
        for link in active where link.evidence.source != .inspection && !conflicts.contains(link.evidence.address) {
            let e = link.evidence
            safe[e.address] = min(safe[e.address] ?? e.observed, e.observed)
        }
        addresses = safe
        inspections = Set(asset.links.filter { $0.evidence.source == .inspection }.map(\.evidence.sourceID))
    }

    public func since(_ host: ScanHost) -> Date? {
        guard let address = DeviceAddress(host.ip), let start = addresses[address] else { return nil }
        let records = asset.links.filter {
            !$0.candidate && $0.replacedBy == nil && $0.evidence.address == address && $0.evidence.source != .inspection
        }
        let macs = Set(records.compactMap(\.evidence.mac))
        if let mac = host.mac {
            guard let normalized = NetScan.normalizeMAC(mac), macs == [normalized] else { return nil }
        } else if !macs.isEmpty { return nil }
        return start
    }

    public func devices(in project: InspectionProject) -> [InspectionDevice] {
        guard project.siteID == siteID else { return [] }
        return project.devices.filter { inspections.contains(project.id.uuidString + "/" + $0.id.uuidString) }
    }
}

extension QualityHistory {
    public func recent(_ ip: UInt32, since: Date, limit: Int = 12) -> [PingSample] {
        guard limit > 0, let blocks = blocks?[ip] else { return [] }
        var readings: [PingSample] = []
        for block in blocks.reversed() where block.last >= since {
            var batch: [PingSample] = []
            block.visit(from: since, to: .distantFuture) { t, value in
                batch.append(PingSample(t: t, rtt: value, interval: block.interval))
            }
            readings.insert(contentsOf: batch.suffix(limit - readings.count), at: 0)
            if readings.count == limit { break }
        }
        return readings
    }
}
