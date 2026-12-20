import CryptoKit
import Foundation

public enum ReplayKind: String, CaseIterable, Codable, Sendable {
    case device, snapshot, quality, route, traffic, modbus, inspection, photo, incident

    public var title: String {
        switch self {
        case .device: String(localized: "設備")
        case .snapshot: String(localized: "掃描快照")
        case .quality: ReportSection.quality.title
        case .route: String(localized: "本機路由")
        case .traffic: ReportSection.traffic.title
        case .modbus: "Modbus"
        case .inspection: String(localized: "驗收版本")
        case .incident: String(localized:"故障回溯")
        case .photo: String(localized: "現場照片")
        }
    }
}

public struct ReplaySelection: Sendable {
    public var kinds = Set(ReplayKind.allCases).subtracting([.photo,.incident])
    public var targets: Set<UInt32>
    public var window: DateInterval
    public var includeRegisters = false
    public var masked = true
    public var snapshotIDs: Set<UUID>
    public var versions: Set<Int>
    public var photos: Set<UUID> = []
    public init(input: ReplayInput, window: DateInterval) {
        self.window = window
        targets = input.targets
        snapshotIDs = Set(input.snapshots.map(\.id))
        versions = Set(input.project?.revisions.map(\.id) ?? [])
    }
}

public struct ReplayInput: Sendable {
    public let devices: [SnapshotHost]
    public let snapshots: [ScanSnapshot]
    public let history: QualityHistory
    public let evidence: [ReportEvidence]
    public let project: InspectionProject?
    public let trends: [(ModbusTrend, [Int: ModbusLabel])]
    public let targets: Set<UInt32>

    static func address(_ item: ReportEvidence) -> UInt32? {
        guard let first = item.source.components(separatedBy: " · ").first else { return nil }
        return IPv4.parse(first.components(separatedBy: ":")[0])
    }

    public init(site: Site, devices: [SnapshotHost], snapshots: [ScanSnapshot], history: QualityHistory,
                evidence: [ReportEvidence], project: InspectionProject?, trends: [(ModbusTrend,[Int: ModbusLabel])] = []) {
        self.devices = devices
        self.snapshots = snapshots.filter { $0.siteID == site.id }
        self.history = history
        self.evidence = evidence.filter { $0.siteID == site.id && $0.kind != .diagnostics }
        self.project = project?.siteID == site.id ? project : nil
        self.trends = trends.filter { $0.0.source?.siteID == site.id }
        var ips = Set(history.spans.keys)
        ips.formUnion((devices + self.snapshots.flatMap(\.hosts)).compactMap { IPv4.parse($0.ip) })
        ips.formUnion(self.project?.devices.compactMap { IPv4.parse($0.ip) } ?? [])
        ips.formUnion(self.evidence.compactMap(Self.address))
        ips.formUnion(self.trends.compactMap { $0.0.source.flatMap { IPv4.parse($0.ip) } })
        targets = ips
    }
}

public struct ReplayEntry: Codable, Equatable, Sendable {
    public let kind: ReplayKind
    public let device: Int
    public let field: String
    public let time: Date
    public var end: Date?
    public var interval: Double?
    public var value: Double?
    public var unit: String?
    public var band: QualityBand?
    public var communication: PollStatus?
    public var check: InspectionKind?
    public var status: InspectionStatus?
    public var photo: Data?
    public var photoRole: PhotoRole?
    public var registers: [UInt16]?
    public var mark: IncidentMark?
    public var parent: Int?
    public var errorMS: Double?

    public var text: String {
        if let mark, let lane = IncidentLane(rawValue:field) {
            return IncidentPoint(lane,mark,"",at:time,parent:parent.map { "#\($0)" },value:value,unit:unit ?? "",errorMS:errorMS).detail
        }
        if let status { return (value.map { ModbusTrend.display($0) + " " + (unit ?? "") + " · " } ?? "") + status.title }
        if let communication, communication.failed || communication == .paused { return communication.title }
        if let value { return ModbusTrend.display(value) + " " + (unit ?? "") }
        if let band { return band.title }
        if let photoRole { return photoRole.title }
        return "—"
    }

    public var channel: String {
        var title = field
        if kind == .modbus {
            for table in ModbusTable.allCases {
                title = title.replacingOccurrences(of: " " + table.rawValue + " ", with: " " + table.title + " ")
            }
        }
        return [device == 0 ? "" : "#\(device)", kind.title, check?.title ?? "", title].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A single bounded byte stream. No filesystem paths, extraction, executable types or connection configurations.
public struct ReplayArchive: Codable, Sendable {
    public let finding: IncidentFinding?
    public let caseCursor: Date?
    public let version: Int
    public let masked: Bool
    public let created: Date
    public let window: DateInterval
    public let manifest: [ReplayKind: Int]
    public let entries: [ReplayEntry]
    public let addresses: [Int: String]
    private static let magic = Data("NETSCANNER-REPLAY\n".utf8)
    public static let maxBytes = 64_000_000
    static let maxRows = 120_000

    public enum Problem: LocalizedError {
        case invalid, unsupported, tooLarge, empty
        public var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "封存內容或完整性檢查失敗。")
            case .unsupported: String(localized: "不支援此封存版本。")
            case .tooLarge: String(localized: "封存過大，請縮小時段或減少設備。")
            case .empty: String(localized: "所選範圍沒有可封存的資料。")
            }
        }
    }

    public init(input: ReplayInput, selection: ReplaySelection, created: Date = Date()) throws {
        guard selection.window.duration > 0, selection.targets.isSubset(of: input.targets) else { throw Problem.invalid }
        let keepRaw = selection.includeRegisters && !selection.masked && selection.kinds.contains(.modbus)
        finding = nil
        caseCursor = nil
        version = keepRaw ? 2 : 1
        self.created = created
        masked = selection.masked
        window = selection.window
        let ids = Dictionary(uniqueKeysWithValues: selection.targets.sorted().enumerated().map { ($1, $0+1) })

        var rows: [ReplayEntry] = []
        var photoBytes = 0
        func selected(_ t: Date) -> Bool { t >= selection.window.start && t < selection.window.end }
        func add(_ item: ReplayEntry) throws {
            try Task.checkCancellation()
            guard rows.count < Self.maxRows else { throw Problem.tooLarge }
            rows.append(item)
        }
        if selection.kinds.contains(.device) {
            for (ip,id) in ids.sorted(by: { $0.value < $1.value }) {
                let host = input.devices.first { IPv4.parse($0.ip) == ip }
                let name = selection.masked ? "" : String((host?.displayName ?? "—").prefix(160))
                try add(.init(kind: .device, device: id, field: name, time: created))
            }
        }
        if selection.kinds.contains(.snapshot) {
            for (index, snap) in input.snapshots.enumerated() where selection.snapshotIDs.contains(snap.id) {
                for host in snap.hosts {
                    guard let ip = IPv4.parse(host.ip), let id = ids[ip] else { continue }
                    let detail = selection.masked ? "" : " " + (host.mac ?? "—")
                    try add(.init(kind: .snapshot, device: id, field: "S\(index+1)" + detail,
                                  time: snap.time, value: Double(host.services.count), unit: "port"))
                }
            }
        }
        if selection.kinds.contains(.quality) {
            for (ip,id) in ids.sorted(by: { $0.value < $1.value }) {
                let result = input.history.result(for: ip, in: selection.window)
                for gap in result.segments where gap.interval == nil {
                    try add(.init(kind: .quality, device: id, field: "ICMP", time: gap.start, end: gap.end, band: gap.band))
                }
                for block in input.history.blocks?[ip] ?? [] {
                    try Task.checkCancellation()
                    block.visit(from: selection.window.start, to: selection.window.end) { t, latency in
                        guard rows.count <= Self.maxRows else { return }
                        rows.append(.init(kind: .quality, device: id, field: "ICMP", time: t, interval: block.interval,
                                          value: latency, unit: "ms", band: latency == nil ? .timeout : .reply))
                    }
                    guard rows.count <= Self.maxRows else { throw Problem.tooLarge }
                }
            }
        }
        if selection.kinds.contains(.route) {
            for (i,change) in input.history.routes.enumerated() where selected(change.time) {
                let label = selection.masked ? "#\(i+1)" : String(change.text.prefix(128))
                try add(.init(kind: .route, device: 0, field: label, time: change.time))
            }
        }
        for (n,item) in input.evidence.enumerated() {
            let kind: ReplayKind = item.kind == .traffic ? .traffic : .modbus
            guard selection.kinds.contains(kind), let ip = ReplayInput.address(item), let id = ids[ip] else { continue }
            for (i, reading) in item.readings.enumerated() where selected(reading.time) {
                let point = selection.masked ? "#\(i+1)" : String(reading.label.prefix(128))
                let unit = try Self.unit(reading.unit, masked: selection.masked)
                try add(.init(kind: kind, device: id, field: "E\(n+1) " + point, time: reading.time, value: reading.value, unit: unit))
            }
            for event in item.pollEvents ?? [] where selected(event.start) {
                try add(.init(kind: .modbus, device: id, field: "E\(n+1) ×\(event.count)", time: event.start,
                              end: event.end, communication: event.status))
            }
        }
        if selection.kinds.contains(.modbus) {
            for (trend,labels) in input.trends {
                guard let source = trend.source, let ip = IPv4.parse(source.ip), let id = ids[ip] else { continue }
                for (index,address) in trend.addresses.enumerated() {
                    let label = labels[address]
                    let unit = try Self.unit(label?.unit ?? "", masked: selection.masked)
                    let point = "U\(source.unit) \(source.table.rawValue) \(address)"
                    for read in trend.reads where selected(read.t) {
                        try add(.init(kind: .modbus, device: id, field: point, time: read.t, interval: source.interval,
                                      value: read.value(index, label: label), unit: unit, communication: read.status,
                                      registers: keepRaw ? trend.registers(index, from: read) : nil))
                    }
                }
            }
        }
        if let project = input.project {
            if selection.kinds.contains(.inspection) {
                for v in project.revisions where selection.versions.contains(v.id) {
                    for device in v.devices {
                        guard let ip = IPv4.parse(device.ip), let id = ids[ip] else { continue }
                        for task in device.tasks {
                            let sample = task.samples.last
                            let criterion = task.kind.automatic ? " " + task.rule.text(task.kind) : ""
                            try add(.init(kind: .inspection, device: id, field: "R\(v.id)" + criterion, time: sample?.time ?? v.time,
                                          end: v.time, value: sample?.value, unit: sample?.value == nil ? nil : "ms",
                                          check: task.kind, status: task.status))
                        }
                    }
                }
            }
            if selection.kinds.contains(.photo) {
                for photo in project.photos where selection.photos.contains(photo.id) {
                    guard !selection.masked || photo.include,
                          let device = project.devices.first(where: { $0.id == photo.deviceID }),
                          let ip = IPv4.parse(device.ip), let id = ids[ip] else { continue }
                    let clean = try InspectionPhoto.sanitize(photo.jpeg)
                    photoBytes += clean.count
                    guard photoBytes <= 24_000_000 else { throw Problem.tooLarge }
                    try add(.init(kind: .photo, device: id, field: "", time: created, photo: clean, photoRole: photo.role))
                }
            }
        }
        guard !rows.isEmpty else { throw Problem.empty }
        let included = Set(rows.map(\.device))
        addresses = selection.masked ? [:] : Dictionary(uniqueKeysWithValues: ids.filter { included.contains($0.value) }.map { ($1, IPv4.string($0)) })
        entries = rows.sorted { $0.time < $1.time }
        manifest = Dictionary(grouping: rows, by: \.kind).mapValues(\.count)
    }

    private static func unit(_ value: String, masked: Bool) throws -> String {
        guard value.count <= 40 else { throw Problem.invalid }
        if masked && (value.contains("@") || value.contains(":") || value.contains("=") || value.contains("://") || IPv4.parse(value) != nil) {
            throw Problem.invalid
        }
        return value
    }

    public func encoded() throws -> Data {
        try Task.checkCancellation()
        let body = try JSONEncoder().encode(self)
        guard body.count <= Self.maxBytes - Self.magic.count - 32 else { throw Problem.tooLarge }
        return Self.magic + Data(SHA256.hash(data: body)) + body
    }

    public func write(to url: URL) throws {
        let data = try encoded()
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> Self {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        return try decode(input.read(upToCount: maxBytes+1) ?? Data())
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw Problem.tooLarge }
        guard data.starts(with: magic), data.count > magic.count+32 else { throw Problem.invalid }
        let body = data.dropFirst(magic.count+32)
        guard data.dropFirst(magic.count).prefix(32).elementsEqual(SHA256.hash(data: body)) else { throw Problem.invalid }
        // Reject path-bearing or extended manifests even if somebody recomputed the checksum.
        let fields: Set<String> = ["version","masked","created","window","manifest","entries","addresses"]
        guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(root.keys) == fields || Set(root.keys) == fields.union(["finding","caseCursor"]), let items = root["entries"] as? [[String: Any]],
              items.count <= maxRows else { throw Problem.invalid }
        let allowed: Set<String> = ["kind","device","field","time","end","interval","value","unit","band",
                                    "communication","check","status","photo","photoRole","registers"]
        let incidentFields: Set<String> = ["kind","device","field","time","end","value","unit","mark","parent","errorMS"]
        let isIncident = root["finding"] != nil
        guard items.allSatisfy({ Set($0.keys).isSubset(of: isIncident ? incidentFields : allowed) }) else { throw Problem.invalid }
        let archive = try JSONDecoder().decode(Self.self, from: body)
        guard [1,2,3].contains(archive.version) else { throw Problem.unsupported }
        guard isIncident == (archive.version == 3),
              isIncident ? archive.incident != nil : !archive.entries.contains(where:{ $0.kind == .incident }) else {
            throw Problem.invalid
        }
        guard !archive.entries.isEmpty, archive.entries.count <= maxRows, archive.window.duration > 0,
              !archive.masked || archive.addresses.isEmpty,
              archive.manifest == Dictionary(grouping: archive.entries, by: \.kind).mapValues(\.count) else { throw Problem.invalid }
        var last = Date.distantPast
        var size = 0
        for item in archive.entries {
            try Task.checkCancellation()
            guard item.time >= last, item.field.count <= 240, (item.unit?.count ?? 0) <= 40,
                  (0...maxRows).contains(item.device), item.interval.map({ $0 > 0 }) ?? true,
                  (item.photo != nil) == (item.kind == .photo) else { throw Problem.invalid }
            if let registers = item.registers {
                guard archive.version == 2, !archive.masked, item.kind == .modbus,
                      item.communication == .connected || item.communication == .recovered,
                      [1,2,4].contains(registers.count) else { throw Problem.invalid }
            }
            last = item.time
            if let photo = item.photo {
                size += photo.count
                guard size <= 24_000_000, photo.starts(with: [0xff,0xd8]) else { throw Problem.invalid }
                _ = try InspectionPhoto.sanitize(photo)
            }
        }
        return archive
    }
}

public struct ReplayTrack: Identifiable, Sendable {
    public let id: String
    public let device: Int
    public let kind: ReplayKind
    public let items: [ReplayEntry]

    private func bound(_ time: Date, after: Bool) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo+hi)/2
            if items[mid].time < time || (after && items[mid].time == time) { lo = mid+1 } else { hi = mid }
        }
        return lo
    }

    public func indices(in range: DateInterval) -> Range<Int> {
        bound(range.start, after: false)..<bound(range.end, after: true)
    }

    /// Search locally. A point observation must not fill the next missing interval.
    public func sample(at time: Date) -> ReplayEntry? {
        let lo = bound(time, after: true)
        guard lo > 0 else { return nil }
        let item = items[lo-1]
        if item.time == time { return item }
        if let end = item.end, time < end, item.kind != .inspection { return item }
        if let period = item.interval, time.timeIntervalSince(item.time) < period { return item }
        return nil
    }
}

extension ReplayArchive {
    public var tracks: [ReplayTrack] {
        Dictionary(grouping: entries, by: \.channel).compactMap { title, items in
            guard let first = items.first else { return nil }
            return ReplayTrack(id: title, device: first.device, kind: first.kind, items: items)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}
