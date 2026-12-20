import Foundation
import Security
import CryptoKit
import Network

public struct HTTPSService: Codable, Hashable, Sendable, Identifiable {
    public let host: String
    public let port: UInt16
    public var id: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return "https://" + name + (port == 443 ? "" : ":\(port)")
    }

    public init?(_ input: String) {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let url = value.contains("://") ? value : "https://" + value
        guard let parts = URLComponents(string:url), parts.scheme?.lowercased() == "https",
              let name = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["","/"].contains(parts.path),
              !(parts.percentEncodedHost ?? "").contains("%"), !value.contains("\\"),
              let port = UInt16(exactly:parts.port ?? 443), port > 0 else { return nil }
        let raw = name.hasPrefix("[") && name.hasSuffix("]") ? String(name.dropFirst().dropLast()) : name
        guard ServiceHost.valid(raw) else { return nil }
        host = DeviceAddress(raw)?.description ?? raw
        self.port = port
    }
}

public struct CertificateObservation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let service: HTTPSService
    public let time: Date
    public let issuer: String
    public let fingerprint: String
    public let start: Date
    public let end: Date
    public let dns: [String]
    public let ips: [String]
    public let trusted: Bool
    public let trustReason: String

    public var nameMatches: Bool {
        if let address = DeviceAddress(service.host) {
            return ips.contains { DeviceAddress($0) == address }
        }
        return dns.contains { name in
            let pattern = name.lowercased()
            if pattern == service.host { return true }
            guard pattern.hasPrefix("*."), !pattern.dropFirst().contains("*"),
                  pattern.split(separator:".").count >= 3,
                  let dot = service.host.firstIndex(of:".") else { return false }
            return service.host[dot...] == pattern.dropFirst()
        }
    }

    public func days(at now: Date) -> Int { Int(floor(end.timeIntervalSince(now)/86400)) }
    public func valid(at now: Date) -> Bool { start <= now && now < end }

    static func parse(_ cert: SecCertificate, service: HTTPSService, at time: Date,
                      trusted: Bool, reason: String) -> Self? {
        let keys = [kSecOIDX509V1ValidityNotAfter,kSecOIDX509V1ValidityNotBefore,kSecOIDSubjectAltName,kSecOIDX509V1IssuerName]
        guard let fields = SecCertificateCopyValues(cert,keys as CFArray,nil) as? [String:[String:Any]] else { return nil }
        let value = kSecPropertyKeyValue as String
        let label = kSecPropertyKeyLabel as String
        func date(_ key: CFString) -> Date? {
            (fields[key as String]?[value] as? NSNumber).map { Date(timeIntervalSinceReferenceDate:$0.doubleValue) }
        }
        guard let before = date(kSecOIDX509V1ValidityNotBefore), let after = date(kSecOIDX509V1ValidityNotAfter),
              before < after else { return nil }
        let names = fields[kSecOIDSubjectAltName as String]?[value] as? [[String:Any]] ?? []
        func values(_ title: String) -> [String] {
            names.filter { $0[label] as? String == title }.compactMap { $0[value] as? String }
        }
        let issuer = fields[kSecOIDX509V1IssuerName as String]?[value] as? [[String:Any]] ?? []
        let cn = issuer.first { $0[label] as? String == kSecOIDCommonName as String }?[value] as? String
        let hash = SHA256.hash(data:SecCertificateCopyData(cert) as Data).map { String(format:"%02X",$0) }.joined(separator:":")
        return Self(id:UUID(),service:service,time:time,issuer:cn ?? issuer.compactMap { $0[value] as? String }.joined(separator:" · "),
                    fingerprint:hash,start:before,end:after,dns:values("DNS Name"),ips:values("IP Address"),
                    trusted:trusted,trustReason:reason)
    }

    /// Evaluate the system chain independently of the SAN comparison. No trust settings are changed.
    static func inspect(_ chain: [SecCertificate], for service: HTTPSService, at date: Date) -> Self? {
        var trust: SecTrust?
        guard let leaf = chain.first, SecTrustCreateWithCertificates(chain as CFArray,SecPolicyCreateSSL(true,nil),&trust) == errSecSuccess,
              let trust, SecTrustSetNetworkFetchAllowed(trust,false) == errSecSuccess,
              SecTrustSetVerifyDate(trust,date as CFDate) == errSecSuccess else { return nil }
        var error: CFError?
        let valid = SecTrustEvaluateWithError(trust,&error)
        return parse(leaf,service:service,at:date,trusted:valid,reason:error.map { ($0 as Error).localizedDescription } ?? "")
    }

    #if QA
    public static func fixture(_ n: Int) -> Self {
        let example = ["edge.example.test","nas.example.test","panel.example.test"][n]
        let now = Date()
        return Self(id:UUID(),service:HTTPSService(example)!,time:now,issuer:"NetScanner QA CA",
                    fingerprint:String(repeating:"C2:B7:90:02:",count:7)+"B0:C1:7E:26",
                    start:now.addingTimeInterval(-45*86400),end:now.addingTimeInterval([13.5,42.5,-1.5][n]*86400),
                    dns:[n == 1 ? "legacy.example.test" : example],ips:[],trusted:n != 2,trustReason:"")
    }
    #endif
}

public struct CertificateEntry: Identifiable, Codable, Sendable {
    public let service: HTTPSService
    public var id: String { service.id }
    public private(set) var history: [CertificateObservation] = []
    public private(set) var lastFailure: Date?
    public private(set) var reason = ""
    public private(set) var thresholds = [90,60,30,14,7]
    public private(set) var reached: Set<Int> = []
    public private(set) var alerts: [ExpiryReminder] = []
    public var latest: CertificateObservation? { history.last }
    public var notices = false

    public struct ExpiryReminder: Identifiable, Codable, Sendable {
        public let id: UUID
        public let date: Date
        public let threshold: Int
        public let fingerprint: String
    }

    public init(service: HTTPSService) { self.service = service }

    public mutating func setThresholds(_ list: [Int]) throws {
        guard !list.isEmpty, list.count <= 20, list.allSatisfy({ (1...3650).contains($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        thresholds = Set(list).sorted(by:>)
    }
    public mutating func record(_ item: CertificateObservation) {
        guard item.service == service else { return }
        if latest?.fingerprint != item.fingerprint { reached = [] }
        history.append(item)
        if history.count > 100 { history.removeFirst(history.count - 100) }
        lastFailure = nil
        reason = ""
    }
    public mutating func fail(_ text: String, at date: Date) {
        reason = text
        lastFailure = date
    }
    /// Crossing several limits during sleep produces only the closest reminder.
    public mutating func update(at now: Date) -> ExpiryReminder? {
        guard let latest else { return nil }
        let seconds = latest.end.timeIntervalSince(now)
        let due = (thresholds+[0]).filter { seconds <= Double($0)*86400 }
        guard let nearest = due.min(), !reached.contains(nearest) else { return nil }
        reached.formUnion(due)
        let event = ExpiryReminder(id:UUID(),date:now,threshold:nearest,fingerprint:latest.fingerprint)
        alerts.append(event)
        if alerts.count > 200 { alerts.removeFirst(alerts.count-200) }
        return event
    }
}

/// TLS handshake only. The verify callback reads the presented chain, then terminates
/// the connection without accepting a peer or sending an HTTP request.
public final class CertificateProbe: @unchecked Sendable {
    private let queue = DispatchQueue(label:"NetScanner.CertificateProbe")
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<CertificateObservation,Error>?
    private var finished = false
    public init() {}

    public func inspect(_ service: HTTPSService) async throws -> CertificateObservation {
        guard let permit = DeviceGate.shared.readPermit, let port = NWEndpoint.Port(rawValue:service.port),
              HTTPSService(service.id) == service else { throw URLError(.badURL) }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                queue.async { [self] in
                    guard !finished, continuation == nil else { c.resume(throwing:CancellationError()); return }
                    continuation = c
                    let tls = NWProtocolTLS.Options()
                    if DeviceAddress(service.host) == nil {
                        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions,service.host)
                    }
                    sec_protocol_options_set_verify_block(tls.securityProtocolOptions,{ [weak self] _, trust, done in
                        guard let self, !self.finished, DeviceGate.shared.readPermit == permit else { done(false); return }
                        let server = sec_trust_copy_ref(trust).takeRetainedValue()
                        SecTrustSetNetworkFetchAllowed(server,false)
                        let chain = SecTrustCopyCertificateChain(server) as? [SecCertificate] ?? []
                        let item = CertificateObservation.inspect(chain,for:service,at:Date())
                        done(false)
                        if let item, DeviceGate.shared.readPermit == permit { self.finish(.success(item)) }
                        else { self.finish(.failure(URLError(.serverCertificateUntrusted))) }
                    },queue)
                    let conn = NWConnection(host:NWEndpoint.Host(service.host),port:port,using:NWParameters(tls:tls,tcp:.init()))
                    connection = conn
                    conn.stateUpdateHandler = { [weak self] state in
                        if case .failed(let error) = state { self?.finish(.failure(error)) }
                    }
                    guard DeviceGate.shared.ifCurrent(permit,perform:{ conn.start(queue:queue) }) else {
                        finish(.failure(CancellationError())); return
                    }
                    queue.asyncAfter(deadline:.now()+8) { [weak self] in self?.finish(.failure(URLError(.timedOut))) }
                }
            }
        } onCancel: { [self] in queue.async { self.finish(.failure(CancellationError())) } }
    }

    private func finish(_ result: Result<CertificateObservation,Error>) {
        guard !finished else { return }
        finished = true
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        continuation?.resume(with:result)
        continuation = nil
    }
}
