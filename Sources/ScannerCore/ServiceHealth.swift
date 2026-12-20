import Foundation
import Observation

public struct ServiceCheck: Codable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case http = "HTTP", a = "A", aaaa = "AAAA", cname = "CNAME"
        var dnsType: UInt16 {
            switch self { case .a:1; case .aaaa:28; case .cname:5; case .http:0 }
        }
    }
    public enum Environment: String, CaseIterable, Codable, Sendable {
        case normal, beforeVPN, afterVPN
        public var title: String {
            switch self {
            case .normal: String(localized:"一般")
            case .beforeVPN: String(localized:"VPN 前")
            case .afterVPN: String(localized:"VPN 後")
            }
        }
    }
    public var kind = Kind.http
    public var endpoint = ""
    public var resolver = ""
    public var expected = "200"
    public var limitMS = 3000
    public var minimumTTL = 0
    public var environment = Environment.normal
    public init() {}

    public var url: URL? {
        guard kind == .http, endpoint.utf8.count <= 1024, !endpoint.contains("\\"),
              let parts = URLComponents(string:endpoint,encodingInvalidCharacters:false),
              let scheme = parts.scheme?.lowercased(), ["https","http"].contains(scheme),
              let host = parts.host, HTTPSService("https://" + host) != nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 80) else { return nil }
        return parts.url
    }
    public var valid: Bool {
        guard (1...60000).contains(limitMS), (0...Int(Int32.max)).contains(minimumTTL) else { return false }
        if kind == .http {
            guard let code = Int(expected), String(code) == expected, (200...399).contains(code) else { return false }
            return url != nil
        }
        guard DeviceAddress(resolver)?.singleTarget == true,
              ServiceHost.valid(endpoint), DeviceAddress(endpoint) == nil else { return false }
        if kind == .cname { return ServiceHost.valid(expected) && DeviceAddress(expected) == nil }
        return DeviceAddress(expected)?.family == (kind == .a ? .v4 : .v6)
    }

    public func sameService(_ other: Self) -> Bool {
        kind == other.kind && endpoint == other.endpoint && (kind == .http || resolver == other.resolver)
            && expected == other.expected && limitMS == other.limitMS && (kind == .http || minimumTTL == other.minimumTTL)
    }
}

public struct DNSAnswer: Hashable, Codable, Sendable {
    public let value: String
    public let ttl: UInt32
}

public struct ServiceSample: Codable, Identifiable, Sendable {
    public private(set) var id = UUID()
    public let check: ServiceCheck
    public let time: Date
    public var statusCode: Int?
    public var redirectHost: String?
    public var certificate: CertificateObservation?
    public var lookupMS: Double?
    public var connectMS: Double?
    public var tlsMS: Double?
    public var firstByteMS: Double?
    public var answers: [DNSAnswer] = []
    public var failure: Failure?

    public enum Failure: String, Codable, Sendable {
        case noResponse, malformed, refused, trust, truncated
        public var title: String {
            switch self {
            case .noResponse: String(localized:"未收到回應")
            case .malformed: String(localized:"無效回應")
            case .refused: String(localized:"來源拒絕請求")
            case .trust: String(localized:"TLS 驗證失敗")
            case .truncated: String(localized:"DNS 回應不完整")
            }
        }
    }

    public init(check: ServiceCheck, time: Date = Date()) {
        self.check = check
        self.time = time
    }
    public var elapsed: Double? { check.kind == .http ? firstByteMS : lookupMS }
    public var passed: Bool {
        guard check.valid, failure == nil, let elapsed, elapsed >= 0, elapsed <= Double(check.limitMS) else { return false }
        switch check.kind {
        case .http: return statusCode == Int(check.expected)
        case .a,.aaaa,.cname:
            return answers.contains { answer in
                guard Int(answer.ttl) >= check.minimumTTL else { return false }
                if check.kind == .cname { return answer.value.lowercased() == check.expected.lowercased() }
                return DeviceAddress(answer.value) == DeviceAddress(check.expected)
            }
        }
    }
    public var response: String {
        if let failure { return failure.title }
        if let statusCode { return "HTTP \(statusCode)" + (redirectHost.map { " → " + $0 } ?? "") }
        return answers.isEmpty ? "—" : answers.map { "\($0.value) · TTL \($0.ttl)" }.joined(separator:" / ")
    }

    public func evidence(siteID: String) -> ReportEvidence {
        let isHTTP = check.kind == .http
        let code = isHTTP ? "HTTP" : "DNS " + check.kind.rawValue
        let rule = code + " = " + check.expected + (isHTTP ? "" : " · TTL ≥ \(check.minimumTTL)") + " · ≤ \(check.limitMS) ms"
        let info = isHTTP ? statusCode.map { "HTTP \($0)" } : answers.map { "\($0.value) TTL \($0.ttl)" }.joined(separator:" / ")
        let reading = ReportEvidence.Reading(rule + " → " + ((info?.isEmpty == false ? info : nil) ?? "—"),
                                             value:elapsed,unit:"ms",status:passed ? .passed : .failed,time:time)
        let names = [check.endpoint] + (check.kind == .cname ? [check.expected] + answers.map(\.value) : [])
        return ReportEvidence(siteID:siteID,kind:.diagnostics,source:check.endpoint + (isHTTP ? "" : " · " + check.resolver),
                              time:time,readings:[reading],dnsName:check.endpoint,serviceNames:names,
                              serviceContext:check.environment)
    }

    public static func availability(_ rows: [ServiceSample]) -> Double? {
        guard !rows.isEmpty else { return nil }
        return Double(rows.filter(\.passed).count)*100/Double(rows.count)
    }

    #if QA
    public static func fixture(_ n: Int, dns: Bool) -> ServiceSample {
        var setup = ServiceCheck()
        setup.kind = dns ? .a : .http
        setup.endpoint = dns ? "app.example.test" : "https://app.example.test/health"
        setup.expected = dns ? "192.0.2.21" : "200"
        setup.resolver = dns ? "192.0.2.1" : ""
        setup.environment = n < 3 ? .beforeVPN : .afterVPN
        var sample = ServiceSample(check:setup,time:Date().addingTimeInterval(Double(n-5)*60))
        sample.lookupMS = Double(n+3)
        if dns { sample.answers = [DNSAnswer(value:n < 3 ? "192.0.2.4" : setup.expected,ttl:300)] }
        else {
            sample.connectMS = 8
            sample.tlsMS = 20
            sample.firstByteMS = Double(n+52)
            sample.statusCode = n == 5 ? 503 : 200
        }
        return sample
    }
    #endif
}

@MainActor @Observable public final class ServiceWatch {
    public var didMeasure: ((ServiceSample) -> Void)?
    public let log: SiteRecord<[ServiceSample]>
    public private(set) var active: ServiceCheck?
    public private(set) var repeating = false
    private var task: Task<Void,Never>?
    private var generation = UUID()
    public init(base: URL, siteID: String) { log = SiteRecord(base:base,siteID:siteID,name:"services",initial:[]) }
    public func start(_ check: ServiceCheck, repeating: Bool) {
        guard active == nil, check.valid, !log.blocked, let permit = DeviceGate.shared.readPermit else { return }
        var rule = check
        if rule.kind == .http { rule.resolver = ""; rule.minimumTTL = 0 }
        self.repeating = repeating
        active = rule
        let token = generation
        task = Task { [weak self] in
            defer { if self?.generation == token { self?.active = nil } }
            repeat {
                guard DeviceGate.shared.readPermit == permit, !Task.isCancelled else { return }
                let result = rule.kind == .http ? await HTTPCheck().run(rule) : await DNSCheck.run(rule)
                guard let result, self?.generation == token, DeviceGate.shared.readPermit == permit,
                      !Task.isCancelled else { return }
                guard self?.log.change({ rows in
                    rows.append(result)
                    if rows.count > 5000 { rows.removeFirst(rows.count-5000) }
                }) == true else { return }
                self?.didMeasure?(result)
                guard repeating else { return }
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            } while self?.generation == token
        }
    }

    public func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        active = nil
    }
}
