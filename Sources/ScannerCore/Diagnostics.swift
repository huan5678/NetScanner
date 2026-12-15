import Foundation
import Observation

public struct DiagnosticList: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name = ""
    public var offline = true
    public var target = ""
    public var dns = ""
    public var port = ""
    public var ping = true
    public var limit = 20

    public init() {}

    public var valid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...60000).contains(limit) else { return false }
        if !target.isEmpty {
            guard let ip = IPv4.parse(target), IPv4.string(ip) == target,
                  ip >> 24 > 0, ip >> 24 < 224 else { return false }
        }
        if !port.isEmpty {
            guard !target.isEmpty, let number = UInt16(port), number > 0, String(number) == port else { return false }
        }
        if dns.isEmpty { return true }
        let host = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
        return host.utf8.count <= 253 && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
            $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

public enum DiagnosticCheck: Int, CaseIterable, Codable, Sendable {
    case local, gateway, dns, route, latency, service

    public var title: String {
        switch self {
        case .local: String(localized: "本機介面")
        case .gateway: String(localized: "預設閘道")
        case .dns: String(localized: "DNS 解析")
        case .route: String(localized: "目標路徑")
        case .latency: String(localized: "往返延遲")
        case .service: String(localized: "指定服務")
        }
    }

    public func condition(_ list: DiagnosticList) -> String {
        switch self {
        case .local: String(localized: "使用中的 IPv4 介面")
        case .gateway: list.offline ? String(localized: "離線案場") : String(localized: "預設路由")
        case .dns: list.dns.isEmpty ? "DNS" : "\(list.dns) · IPv4 · 2 s"
        case .route: list.target.isEmpty ? "IPv4" : list.target
        case .latency: list.target.isEmpty ? "ICMP" : "\(list.target) · ICMP ≤ \(list.limit) ms"
        case .service: list.port.isEmpty ? "TCP" : "\(list.target) · TCP \(list.port) · 2 s"
        }
    }

    public var suggestion: String {
        switch self {
        case .local: String(localized: "確認網卡已連線並取得 IPv4 位址。")
        case .gateway: String(localized: "核對預設路由。無外網案場可選離線清單。")
        case .dns: String(localized: "核對名稱與案場 DNS 設定。")
        case .route: String(localized: "核對 VPN 分流及目標路由。預設路由不代表實際出口。")
        case .latency: String(localized: "核對延遲門檻與 ICMP 回應條件。")
        case .service: String(localized: "確認服務已啟用並核對 TCP 連接埠。")
        }
    }
}

public enum DiagnosticStatus: String, Codable, Sendable {
    case passed, failed, uncertain, unset, skipped, timeout, cancelled

    public var title: String {
        switch self {
        case .passed: String(localized: "通過")
        case .failed: String(localized: "失敗")
        case .uncertain: String(localized: "無法判斷")
        case .unset: String(localized: "未設定")
        case .skipped: String(localized: "略過")
        case .timeout: String(localized: "逾時")
        case .cancelled: String(localized: "已取消")
        }
    }
}

public struct DiagnosticInterface: Hashable, Codable, Sendable {
    public let device: String
    public let ip: String
    public let name: String
    public init(_ device: String, _ ip: String, _ name: String) {
        self.device = device
        self.ip = ip
        self.name = name
    }
}

public struct DiagnosticEvidence: Codable, Sendable {
    public var interfaces: [DiagnosticInterface] = []
    public var gateways: [String] = []
    public var tableAvailable = false
    public var resolved: [String]?
    public var routeDevice: String?
    public var latency: Double?
    public var service: DiagnosticStatus = .timeout
    public var source: String?
    public init() {}

    public enum Path: Equatable, Sendable {
        case observed(DiagnosticInterface), estimated(String), unknown

        public var text: String {
            switch self {
            case .observed(let item): String(localized: "實際觀測") + " · \(item.device) · \(item.ip)"
            case .estimated(let name): String(localized: "推估路徑") + " · \(name)"
            case .unknown: String(localized: "無法判斷")
            }
        }
    }

    public var path: Path {
        if let source {
            let matches = interfaces.filter { $0.ip == source }
            guard matches.count == 1 else { return .unknown }
            return .observed(matches[0])
        }
        guard let routeDevice, interfaces.contains(where: { $0.device == routeDevice }),
              !(interfaces.contains { $0.device.hasPrefix("utun") } && Set(interfaces.map(\.device)).count > 1)
        else { return .unknown }
        return .estimated(routeDevice)
    }

    public func outcome(_ check: DiagnosticCheck, _ list: DiagnosticList) -> (DiagnosticStatus, String) {
        if let status = check.omission(list) { return (status, status.title) }
        switch check {
        case .local:
            return (interfaces.isEmpty ? .failed : .passed, interfaces.map { "\($0.name) · \($0.device) · \($0.ip)" }.joined(separator: "\n"))
        case .gateway:
            if !tableAvailable { return (.uncertain, String(localized: "無法判斷")) }
            return gateways.isEmpty ? (.failed, String(localized: "沒有預設閘道")) : (.passed, gateways.joined(separator: "\n"))
        case .dns:
            guard let resolved else { return (.timeout, DiagnosticStatus.timeout.title) }
            return resolved.isEmpty ? (.failed, String(localized: "未取得 IPv4 位址")) : (.passed, resolved.joined(separator: ", "))
        case .route:
            return (path == .unknown ? .uncertain : .passed, path.text)
        case .latency:
            guard let latency else { return (.timeout, DiagnosticStatus.timeout.title) }
            return (latency <= Double(list.limit) ? .passed : .failed, String(format: "%.2f ms", latency))
        case .service:
            return (service, "TCP \(list.port) · " + service.title)
        }
    }
}

extension DiagnosticCheck {
    func omission(_ list: DiagnosticList) -> DiagnosticStatus? {
        switch self {
        case .gateway where list.offline, .latency where !list.ping: return .skipped
        case .dns where list.dns.isEmpty, .route where list.target.isEmpty,
             .latency where list.target.isEmpty, .service where list.port.isEmpty || list.target.isEmpty: return .unset
        default: return nil
        }
    }
}

public struct DiagnosticRecord: Codable, Identifiable, Sendable {
    public let id: DiagnosticCheck
    public let time: Date
    public let milliseconds: Int
    public let status: DiagnosticStatus
    public let result: String
    public let condition: String
    public let suggestion: String

    init(_ check: DiagnosticCheck, list: DiagnosticList, start: Date, outcome: (DiagnosticStatus,String)) {
        id = check
        time = start
        milliseconds = max(0, Int(Date().timeIntervalSince(start) * 1000))
        status = outcome.0
        result = outcome.1.isEmpty ? status.title : outcome.1
        condition = check.condition(list)
        switch status {
        case .passed: suggestion = "—"
        case .cancelled: suggestion = String(localized: "重新檢查")
        case .unset, .skipped: suggestion = String(localized: "編輯檢查清單")
        default: suggestion = check.suggestion
        }
    }
}

@MainActor @Observable public final class Diagnostics {
    public typealias Probe = @Sendable (DiagnosticCheck, DiagnosticList, DiagnosticEvidence) async -> DiagnosticEvidence
    public private(set) var lists: [DiagnosticList]
    public private(set) var selected: DiagnosticList
    public private(set) var evidence = DiagnosticEvidence()
    public private(set) var records: [DiagnosticRecord] = []
    public private(set) var active: DiagnosticCheck?
    private var token = UUID()
    private var started = Date()
    private var task: Task<Void,Never>?
    private let defaults: UserDefaults
    private let key: String

    public init(site: Site, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = site.key("diagnostics.v1")
        let data = defaults.data(forKey: key) ?? Data()
        let saved = (try? JSONDecoder().decode([DiagnosticList].self, from: data))?.filter(\.valid) ?? []
        var initial = DiagnosticList()
        initial.name = String(localized: "離線案場")
        var general = DiagnosticList()
        general.name = String(localized: "一般網路")
        general.offline = false
        lists = saved.isEmpty ? [initial,general] : saved
        selected = saved.first ?? initial
    }

    public func select(_ list: DiagnosticList) {
        guard list.valid else { return }
        cancel()
        selected = list
        evidence = .init()
        records = []
        lists.removeAll { $0.id == list.id }
        lists.insert(list, at: 0)
        if let data = try? JSONEncoder().encode(lists) { defaults.set(data, forKey: key) }
    }

    public static let csvHeader = ["site","list","time","ms","check","condition","status","result","suggestion"]

    public func csvRows(site: Site) -> [[String]] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return records.map { r in
            [site.name, selected.name, iso.string(from: r.time), String(r.milliseconds), r.id.title,
             r.condition, r.status.title, r.result, r.suggestion].map { field in
                guard let first = field.trimmingCharacters(in: .whitespacesAndNewlines).first,
                      "=+-@".contains(first) else { return field }
                return "'" + field
            }
        }
    }

    public func cancel() {
        token = UUID()
        task?.cancel()
        task = nil
        guard let active else { return }
        for check in DiagnosticCheck.allCases where !records.contains(where: { $0.id == check }) {
            records.append(.init(check, list: selected, start: check == active ? started : Date(),
                                 outcome: (.cancelled, DiagnosticStatus.cancelled.title)))
        }
        self.active = nil
    }

    public func start(probe: @escaping Probe = { await DiagnosticProbe.run($0, $1, $2) }) {
        guard selected.valid else { return }
        cancel()
        records = []
        evidence = .init()
        active = .local
        started = Date()
        let generation = token
        task = Task { [weak self] in
            guard let self else { return }
            // 先取得指定 TCP 連線的來源，再判斷該目標的出口。
            for check in [DiagnosticCheck.local, .gateway, .dns, .latency, .service, .route] {
                guard generation == token, !Task.isCancelled else { return }
                active = check
                started = Date()
                if check.omission(selected) == nil {
                    let next = await probe(check, selected, evidence)
                    guard generation == token, !Task.isCancelled else { return }
                    evidence = next
                }
                records.append(.init(check, list: selected, start: started, outcome: evidence.outcome(check, selected)))
            }
            active = nil
            task = nil
        }
    }
}
