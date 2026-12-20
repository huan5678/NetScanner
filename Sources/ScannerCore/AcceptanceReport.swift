import Foundation

/// Match the running app, including when AppleLanguages overrides the Mac's region.
public enum ReportLanguage {
    public static var locale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
    }

    // Earlier builds stored translated diagnostic titles. Match only known generated fields.
    static func translations(_ key: String) -> Set<String> {
        var values: Set<String> = [key]
        for language in Bundle.main.localizations {
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
                  let bundle = Bundle(path: path) else { continue }
            values.insert(bundle.localizedString(forKey: key, value: key, table: nil))
        }
        return values
    }
}

extension ModbusTable {
    public var title: String {
        switch self {
        case .holdingRegisters: String(localized: "保持暫存器")
        case .inputRegisters: String(localized: "輸入暫存器")
        case .coils: String(localized: "線圈")
        case .discreteInputs: String(localized: "離散輸入")
        }
    }
}

/// Only presentation data crosses this boundary. Never serialize a host session, configuration or protocol response.
public struct ReportEvidence: Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case diagnostics, traffic, modbus
        public var title: String {
            switch self {
            case .diagnostics: String(localized: "網路診斷")
            case .traffic: String(localized: "介面健康")
            case .modbus: "Modbus"
            }
        }
    }
    public struct Reading: Codable, Sendable {
        public let label: String
        public let check: DiagnosticCheck?
        public let value: Double?
        public let unit: String
        public let status: DiagnosticStatus?
        public let time: Date
        public init(_ label: String, value: Double?, unit: String = "", status: DiagnosticStatus? = nil, time: Date, check: DiagnosticCheck? = nil) {
            self.check = check
            self.label = label
            self.value = value?.isFinite == true ? value : nil
            self.unit = unit
            self.status = status
            self.time = time
        }
    }
    public var displaySource: String {
        if let serviceContext { return source + " · " + serviceContext.title }
        let parts = source.components(separatedBy: " · ")
        switch kind {
        case .traffic where parts.count == 3 && parts[1] == "IF-MIB" && parts[2] == "5 min":
            return parts[0] + " · IF-MIB · " + String(localized: "5 分鐘")
        case .modbus where parts.count == 3:
            guard let table = ModbusTable(rawValue: parts[2]) else { return source }
            let title = table.title
            return parts[0] + " · " + parts[1].replacingOccurrences(of: "Unit ", with: "Unit ID ") + " · " + title
        default: return source
        }
    }

    public func displayLabel(_ reading: Reading) -> String {
        if kind == .traffic && reading.label.hasPrefix("ifIndex ") {
            return String(localized: "介面索引") + " " + reading.label.dropFirst(8)
        }
        guard kind == .diagnostics else { return reading.label }
        var condition = reading.label
        let check: DiagnosticCheck
        if let stored = reading.check {
            check = stored
        } else {
            let parts = condition.components(separatedBy: " · ")
            guard let title = parts.first, parts.count > 1,
                  let known = DiagnosticCheck.allCases.first(where: { ReportLanguage.translations($0.titleKey).contains(title) }) else {
                return condition
            }
            check = known
            condition = parts.dropFirst().joined(separator: " · ")
        }
        switch check {
        case .local: condition = String(localized: "使用中的 IPv4 介面")
        case .gateway: condition = reading.status == .skipped ? String(localized: "離線案場") : String(localized: "預設路由")
        default: break
        }
        return check.title + " · " + condition
    }

    public let id: UUID
    public let siteID: String
    public let kind: Kind
    public let source: String
    public let time: Date
    public let readings: [Reading]
    public let dnsName: String?
    public let pollEvents: [PollEvent]?
    public let serviceNames: [String]?
    public let serviceContext: ServiceCheck.Environment?

    public init(siteID: String, kind: Kind, source: String, time: Date, readings: [Reading], dnsName: String? = nil, pollEvents: [PollEvent]? = nil,
                serviceNames: [String]? = nil, serviceContext: ServiceCheck.Environment? = nil) {
        id = UUID()
        self.siteID = siteID
        self.kind = kind
        self.source = source
        self.time = time
        self.readings = readings
        self.dnsName = dnsName
        self.pollEvents = pollEvents
        self.serviceNames = serviceNames
        self.serviceContext = serviceContext
    }
}

public struct EvidenceArchive: Sendable {
    private let folder: URL
    private let siteID: String
    public init(base: URL, siteID: String) {
        self.siteID = siteID
        folder = base.appendingPathComponent(Data(siteID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_"))
    }
    public func save(_ item: ReportEvidence) throws {
        guard item.siteID == siteID else { throw SnapshotError.wrongSite }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(item).write(to: folder.appendingPathComponent(item.id.uuidString + ".json"), options: .atomic)
    }
    public func load() throws -> [ReportEvidence] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { url -> ReportEvidence in
                let item = try JSONDecoder().decode(ReportEvidence.self, from: Data(contentsOf: url))
                guard item.siteID == siteID else { throw SnapshotError.wrongSite }
                return item
            }.sorted { $0.time > $1.time }
    }
}

public enum ReportSection: String, Codable, CaseIterable, Sendable {
    case inventory, changes, quality, diagnostics, traffic, modbus, issues
    public var title: String {
        switch self {
        case .inventory: String(localized: "設備清單")
        case .changes: String(localized: "快照差異")
        case .quality: String(localized: "連線品質")
        case .diagnostics: ReportEvidence.Kind.diagnostics.title
        case .traffic: ReportEvidence.Kind.traffic.title
        case .modbus: "Modbus"
        case .issues: String(localized: "異常與待辦")
        }
    }
}

public enum ReportMask: String, Codable, CaseIterable, Sendable {
    case ip, mac, name, engineer
    public var title: String {
        switch self {
        case .ip: String(localized: "IP 位址")
        case .mac: String(localized: "MAC 位址")
        case .name: String(localized: "設備名稱")
        case .engineer: String(localized: "檢測人員")
        }
    }
}

public enum ReportVerdict: String, Codable, CaseIterable, Sendable {
    case pass, fail, missing
    public var title: String {
        switch self {
        case .pass: String(localized: "通過")
        case .fail: String(localized: "未通過")
        case .missing: String(localized: "缺資料")
        }
    }
}

public struct ManualCheck: Codable, Identifiable, Equatable, Sendable {
    public private(set) var id = UUID()
    public var title = ""
    public var condition = ""
    public var result = ""
    public var verdict = ReportVerdict.missing
    public var time = Date()
    public init() {}
}

public struct ReportDraft: Codable, Equatable, Sendable {
    public var project = ""
    public var engineer = ""
    public var date = Date()
    public var note = ""
    public var sections = Set(ReportSection.allCases)
    public var masks: Set<ReportMask> = [.ip,.mac,.name]
    public var before: UUID?
    public var after: UUID?
    public var sources: [ReportEvidence.Kind: UUID] = [:]
    public var qualityIPs: Set<UInt32> = []
    public var start = Date().addingTimeInterval(-3600)
    public var end = Date()
    public var zone = TimeZone.current
    public var minSamples = 100
    public var minCoverage = 95.0
    public var maxLatency = 30.0
    public var maxOutage = 15.0
    public var minDevices = 1
    public var maxMissing = 0
    public var lossLimit = 1.0
    public var maxErrors = 0
    public var point = 0
    public var lower = 210.0
    public var upper = 240.0
    public var manual: [ManualCheck] = []
    public var includeAddressDiagnostics: Bool?
    public init() {}
}

public struct ReportInput: Sendable {
    public let site: Site
    public let snapshots: [ScanSnapshot]
    public let evidence: [ReportEvidence]
    public let history: QualityHistory
    public let inspection: InspectionProject?
    public let addresses: [AddressReading]
    public init(site: Site, snapshots: [ScanSnapshot], evidence: [ReportEvidence], history: QualityHistory, inspection: InspectionProject? = nil, addresses: [AddressReading] = []) {
        self.addresses = addresses.filter { $0.siteID == site.id }
        self.inspection = inspection?.siteID == site.id ? inspection : nil
        var displaySite = site
        if site.id == Site.legacyID && ReportLanguage.translations("預設案場").contains(site.name) {
            displaySite.name = String(localized: "預設案場")
        }
        self.site = displaySite
        self.snapshots = snapshots.filter { $0.siteID == site.id }.sorted { $0.time < $1.time }
        self.evidence = evidence.filter { $0.siteID == site.id }.sorted { $0.time > $1.time }
        self.history = history
    }
    public func initial() -> ReportDraft {
        var draft = ReportDraft()
        draft.project = site.name
        draft.after = snapshots.last?.id
        draft.before = snapshots.dropLast().last?.id
        draft.qualityIPs = Set(history.spans.keys)
        if let end = history.latestEnd {
            draft.end = end
            let first = history.spans.values.compactMap { $0.first?.start }.min() ?? draft.start
            draft.start = max(end.addingTimeInterval(-3600), Date(timeIntervalSinceReferenceDate: floor(first.timeIntervalSinceReferenceDate)))
        }
        for kind in ReportEvidence.Kind.allCases {
            draft.sources[kind] = evidence.first { $0.kind == kind }?.id
        }
        return draft
    }
}

public struct ReportFilter {
    private let literals: [String]
    private let patterns: [NSRegularExpression]
    private let maskAddresses: Bool
    public let examples: [ReportMask: String]
    public init(input: ReportInput, draft: ReportDraft) {
        maskAddresses = draft.masks.contains(.ip)
        let devices = input.snapshots.filter { $0.id == draft.after || $0.id == draft.before }
            .sorted { $0.time > $1.time }.flatMap(\.hosts)
        var values = Set<String>()
        if draft.masks.contains(.name) {
            for device in input.inspection?.devices ?? [] { values.insert(device.name) }
            for item in input.evidence { values.formUnion(item.serviceNames ?? []) }
            for name in input.evidence.compactMap(\.dnsName) { values.insert(name) }
            for host in input.snapshots.flatMap(\.hosts) {
                if let alias = host.alias { values.insert(alias) }
                if let name = host.name { values.insert(name) }
            }
        }
        if draft.masks.contains(.engineer) { values.insert(draft.engineer) }
        literals = values.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        var regex: [NSRegularExpression] = []
        if draft.masks.contains(.ip) {
            regex.append(try! NSRegularExpression(pattern: #"(?<![0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])"#))
        }
        if draft.masks.contains(.mac) {
            regex.append(try! NSRegularExpression(pattern: #"(?i)(?<![a-f0-9:])(?:(?:[a-f0-9]{2}:){5}[a-f0-9]{2}|(?:[a-f0-9]{2}-){5}[a-f0-9]{2}|[a-f0-9]{12})(?![a-f0-9:])"#))
        }
        patterns = regex
        let fallbackIP = input.addresses.first?.address.description ?? input.evidence.first(where: { draft.sources[$0.kind] == $0.id })?.source.components(separatedBy: " · ").first
        examples = [.ip: devices.first?.ip ?? draft.qualityIPs.min().map(IPv4.string) ?? fallbackIP ?? "—",
                    .mac: devices.compactMap(\.mac).first ?? "—",
                    .name: devices.first?.displayName ?? "—", .engineer: draft.engineer]
    }
    public func clean(_ raw: String) -> String {
        var text = maskAddresses ? DeviceAddress.maskIPv6(raw) : raw
        for literal in literals {
            text = text.replacingOccurrences(of: literal, with: "•••", options: .caseInsensitive)
        }
        for regex in patterns {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "•••")
        }
        return text
    }
}

/// The PDF renderer receives no original host/session objects.
public struct AcceptanceReport: Sendable {
    public struct Check: Sendable {
        public let title, source, measured, condition: String
        public let verdict: ReportVerdict
    }
    public struct Table: Sendable {
        public let title, source: String
        public let headers: [String]
        public let rows: [[String]]
    }
    public let project, site, engineer, date, note: String
    public let checks: [Check]
    public let tables: [Table]
    public struct Timeline: Sendable {
        public let source: String
        public let result: WindowResult
    }
    public let timelines: [Timeline]
    public let inspectionSummary: String?
    public let inspectionCount: Int
    public struct Attachment: Sendable {
        public let title: String
        public let jpeg: Data
    }
    public let attachments: [Attachment]
    public let revisionCaption: String
    public func count(_ status: ReportVerdict) -> Int { checks.filter { $0.verdict == status }.count }
    public var overall: ReportVerdict {
        if count(.fail) > 0 { return .fail }
        return checks.isEmpty || count(.missing) > 0 ? .missing : .pass
    }

    public init(_ input: ReportInput, _ d: ReportDraft) {
        let filter = ReportFilter(input: input, draft: d)
        let clean = filter.clean
        let clock = DateFormatter()
        let locale = ReportLanguage.locale
        clock.locale = locale
        clock.setLocalizedDateFormatFromTemplate("yMMMd")
        let reportDate = clock.string(from: d.date)
        clock.setLocalizedDateFormatFromTemplate("yMdjmmss")
        func stamp(_ t: Date) -> String { clock.string(from: t) }
        func number(_ value: Double) -> String {
            let text = String(value).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
            return text.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
        }
        project = clean(d.project)
        site = clean(input.site.name)
        engineer = clean(d.engineer)
        date = reportDate
        note = clean(d.note)
        var results: [Check] = [], details: [Table] = []
        let old = input.snapshots.first { $0.id == d.before }
        let current = input.snapshots.first { $0.id == d.after }
        let missing = ReportVerdict.missing
        func check(_ section: ReportSection, _ source: String, _ measured: String, _ condition: String, _ pass: Bool?) {
            results.append(Check(title: section.title, source: clean(source), measured: clean(measured),
                                 condition: clean(condition), verdict: pass.map { $0 ? .pass : .fail } ?? missing))
        }
        func table(_ section: ReportSection, _ source: String, _ headers: [String], _ rows: [[String]], sanitized: Bool = false) {
            guard !rows.isEmpty else { return }
            details.append(Table(title: section.title, source: clean(source), headers: headers, rows: sanitized ? rows : rows.map { $0.map(clean) }))
        }
        var ids = [String:Int]()
        for device in (current?.hosts ?? []) + (old?.hosts ?? []) {
            let key = device.mac ?? device.ip
            if ids[key] == nil { ids[key] = ids.count + 1 }
        }
        func deviceName(_ h: SnapshotHost) -> String {
            d.masks.contains(.name) ? "#" + String(ids[h.mac ?? h.ip] ?? 0) : clean(h.displayName)
        }
        func address(_ h: SnapshotHost) -> String { d.masks.contains(.ip) ? "•••" : clean(h.ip) }
        if d.sections.contains(.inventory) {
            let source = current.map { $0.name + " · " + stamp($0.time) } ?? "—"
            check(.inventory, source, current.map { String($0.hosts.count) } ?? "—", "≥ \(d.minDevices)",
                  current.flatMap { $0.limited || $0.targets.isEmpty ? nil : $0.hosts.count >= d.minDevices })
            if let current {
                table(.inventory, source, [ReportMask.name.title,"IP","MAC", String(localized: "連接埠")],
                      current.hosts.map {
                          [deviceName($0), address($0), d.masks.contains(.mac) && $0.mac != nil ? "•••" : clean($0.mac ?? "—"),
                           $0.services.joined(separator: ", ")]
                      }, sanitized: true)
            }
        }
        if d.sections.contains(.changes) {
            let condition = String(localized: "未再出現") + " ≤ \(d.maxMissing)"
            if let old, let current, old.time < current.time, let changes = try? old.differences(to: current) {
                let removed = changes.filter { $0.kind == .missing }.count
                let source = stamp(old.time) + "\n→ " + stamp(current.time)
                let complete = old.comparable(to: current) && !old.targets.isEmpty && !changes.contains { $0.kind == .uncertain }
                check(.changes, source, complete ? String(removed) : "—", condition, complete ? removed <= d.maxMissing : nil)
                func cell(_ host: SnapshotHost?) -> String { host.map { deviceName($0) + " · " + address($0) } ?? "—" }
                table(.changes, source, [String(localized: "狀態"),String(localized: "施工前"),String(localized: "完工")],
                      changes.map { [$0.kind.title, cell($0.before), cell($0.after)] }, sanitized: true)
            } else { check(.changes, "—", "—", condition, nil) }
        }
        var charts: [Timeline] = []
        if d.sections.contains(.quality) {
            let f = d.windowClock()
            let caption = f.string(from: d.start) + " → " + f.string(from: d.end) + " · " + d.zone.identifier +
                " · " + String(localized: "含開始，不含結束")
            let all = Set(input.history.spans.keys).union(d.qualityIPs).sorted()
            func label(_ index: Int) -> String {
                "#\(index + 1) · " + clean(IPv4.string(all[index]))
            }
            if !d.validWindow || d.qualityIPs.isEmpty { check(.quality, caption, "—", "—", nil) }
            if d.validWindow {
                var excluded = [String]()
                let conditions = zip(ReportDraft.metrics, d.limits).map { $0 + " " + $1 }.joined(separator: "\n")
                for i in all.indices {
                    let ip = all[i]
                    guard d.qualityIPs.contains(ip) else { excluded.append(label(i)); continue }
                    let result = input.history.result(for: ip, in: d.window)
                    let source = label(i) + "\n" + caption
                    let verdict = result.verdict(d)
                    let measured = result.values.joined(separator: "\n") + (verdict == .pass ? "" : "\n" + result.reason(d))
                    check(.quality, source, measured, conditions, verdict == .missing ? nil : verdict == .pass)
                    charts.append(Timeline(source: source, result: result))
                    let rows = result.records(f)
                    table(.quality, source, [String(localized: "狀態"), String(localized: "開始時間"), String(localized: "結束時間／間隔")], rows)
                }
                if !excluded.isEmpty {
                    table(.quality, caption, [String(localized: "排除設備"), String(localized: "狀態"), "—"],
                          excluded.map { [$0, String(localized: "未選取"), "—"] })
                }
            }
        }
        timelines = charts
        for kind in ReportEvidence.Kind.allCases {
            let section: ReportSection = kind == .modbus ? .modbus : kind == .traffic ? .traffic : .diagnostics
            guard d.sections.contains(section) else { continue }
            guard let source = input.evidence.first(where: { $0.kind == kind && $0.id == d.sources[kind] }) else {
                check(section, "—", "—", "—", nil)
                continue
            }
            let readings = source.readings
            let caption = source.displaySource + " · " + stamp(source.time)
            let values = readings.compactMap(\.value)
            func measured(_ r: ReportEvidence.Reading) -> String {
                guard let value = r.value else { return "—" }
                let text = kind == .modbus ? ModbusTrend.display(value, locale: locale) : number(value)
                return text + " " + r.unit
            }
            switch kind {
            case .diagnostics:
                let passed = readings.filter { $0.status == .passed }.count
                let failure = readings.contains { $0.status == .failed || $0.status == .timeout }
                check(section, caption, "\(passed)/\(readings.count)", String(localized: "全部通過"),
                      failure ? false : !readings.isEmpty && passed == readings.count ? true : nil)
            case .traffic:
                let total = values.reduce(0,+)
                let complete = !values.isEmpty && values.count == readings.count
                check(section, caption, complete ? number(total) : "—", String(localized: "收發錯誤") + " ≤ \(d.maxErrors)",
                      total > Double(d.maxErrors) ? false : complete ? true : nil)
            case .modbus:
                if let events = source.pollEvents {
                    let eventClock = DateFormatter()
                    eventClock.locale = locale
                    eventClock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS XXX"
                    table(section, caption + " · " + String(localized: "通訊事件"),
                          [String(localized: "狀態"), String(localized: "開始時間"), String(localized: "結束時間"), String(localized: "次數")],
                          events.map { [$0.status.title, eventClock.string(from: $0.start), eventClock.string(from: $0.end), String($0.count)] })
                }
                if readings.indices.contains(d.point) {
                    let r = readings[d.point]
                    check(section, caption + " · " + r.label, measured(r), "\(number(d.lower)) – \(number(d.upper)) \(r.unit)",
                          r.value.map { $0 >= d.lower && $0 <= d.upper })
                } else { check(section, caption, "—", "—", nil) }
            }
            table(section, caption, [String(localized: "名稱"),String(localized: "採樣時間"),String(localized: "結果"),String(localized: "狀態")],
                  readings.map { [source.displayLabel($0), stamp($0.time), measured($0), $0.status?.title ?? "—"] })
        }
        if d.includeAddressDiagnostics == true {
            let masked = d.masks.contains(.ip)
            let observations = input.addresses.sorted { $0.time < $1.time }
            let assetIDs = Set(observations.map(\.asset)).sorted { $0.uuidString < $1.uuidString }
            let numbers = Dictionary(uniqueKeysWithValues: assetIDs.enumerated().map { ($1,$0+1) })
            let grouped = Dictionary(grouping: observations, by: \.asset)
            var addressRows = [[String]]()
            for id in assetIDs {
                guard let list = grouped[id], let n = numbers[id] else { continue }
                let targets = Dictionary(grouping: list, by: \.address)
                for (index,addr) in targets.keys.sorted(by: { $0.description < $1.description }).enumerated() {
                    guard let records = targets[addr], let latest = records.last else { continue }
                    let ref = "#\(n).\(index+1)"
                    let source = ref + " · " + latest.source(mask: masked)
                    let stats = AddressStats(records)
                    let pass: Bool? = latest.status == .reply ? true : latest.status == .timeout ? false : nil
                    check(.diagnostics, source + " · " + stamp(latest.time), latest.result, String(localized: "有回應"), pass)
                    addressRows.append([source, stamp(latest.time), stats.loss.map { WindowResult.format($0) + "%" } ?? "—",
                                        stats.mean.map { WindowResult.format($0) + " ms" } ?? "—"])
                }
            }
            if addressRows.isEmpty { check(.diagnostics, "IPv4 / IPv6", "—", String(localized: "有回應"), nil) }
            table(.diagnostics, String(localized: "雙協定設備"),
                  [String(localized: "來源"),String(localized: "採樣時間"),String(localized: "掉封包率"),String(localized: "平均延遲")], addressRows)
        }
        inspectionCount = input.inspection?.tasks.count ?? 0
        var pictures: [Attachment] = []
        if let work = input.inspection, let latest = work.revisions.last, work.retest == nil {
            revisionCaption = latest.title + " · " + String(localized: "判定時間") + " " + stamp(latest.time) + " · " + clean(latest.reason)
        } else {
            revisionCaption = input.inspection?.retest == nil ? "" : String(localized: "複驗進行中")
        }
        if let work = input.inspection {
            inspectionSummary = ([String(localized: "必測項") + " \(work.tasks.count)"] + InspectionStatus.allCases.map {
                $0.title + " \(work.count($0))"
            }).joined(separator: "  ·  ")
            let caption = clean(work.client) + " · v\(work.conditionVersion)"
            var history: [[String]] = []
            for (i, device) in work.devices.enumerated() {
                let name = d.masks.contains(.name) ? "#\(i+1)" : clean(device.name)
                let target = name + " · " + clean(device.ip)
                for photo in work.photos where photo.include && photo.deviceID == device.id {
                    pictures.append(Attachment(title: name + " · " + photo.role.title, jpeg: photo.jpeg))
                }
                for item in device.tasks {
                    let sample = item.status == .pending ? nil : item.samples.last
                    let source = target + (sample.map { "\n" + stamp($0.time) } ?? "")
                    let verdict: ReportVerdict = item.status == .pass ? .pass : item.status == .fail ? .fail : .missing
                    let measured = sample?.value.map { WindowResult.format($0) + " ms" } ?? item.status.title
                    results.append(Check(title: item.kind.title, source: source,
                                         measured: clean(measured),
                                         condition: item.rule.text(item.kind), verdict: verdict))
                    for reading in item.samples {
                        history.append([target, item.kind.title, stamp(reading.time), clean(reading.text) + " · " + reading.id.uuidString])
                    }
                }
            }
            table(.inventory, caption, [String(localized: "設備"), String(localized: "驗收項目"),
                                        String(localized: "採樣時間"), String(localized: "量測證據")], history, sanitized: true)
        } else { inspectionSummary = nil }
        attachments = pictures
        for item in d.manual {
            let incomplete = [item.title,item.condition,item.result].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            results.append(Check(title: clean(item.title), source: stamp(item.time), measured: clean(item.result),
                                 condition: clean(item.condition), verdict: incomplete ? missing : item.verdict))
        }
        if d.sections.contains(.issues) {
            table(.issues, "", [String(localized: "驗收項目"), String(localized: "狀態"), String(localized: "驗收條件")],
                  results.filter { $0.verdict != .pass }.map { [$0.title,$0.verdict.title,$0.condition] })
        }
        checks = results
        tables = details
    }
}
