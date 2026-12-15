import Darwin
import Foundation
import Network

public enum DiagnosticProbe {
    public static func run(_ check: DiagnosticCheck, _ list: DiagnosticList, _ evidence: DiagnosticEvidence) async -> DiagnosticEvidence {
        var data = evidence
        guard DeviceGate.shared.online, list.valid, check.omission(list) == nil, !Task.isCancelled else { return data }
        switch check {
        case .local:
            data.interfaces = interfaces(await Routes.services())
        case .gateway:
            let routes = await Routes.table()
            data.tableAvailable = !routes.isEmpty
            data.gateways = routes.filter { $0.destination == "default" }.map { "\($0.netif) · \($0.gateway)" }
        case .dns:
            data.resolved = await resolve(list.dns)
        case .route:
            guard data.source == nil else { break }
            let text = await NetScan.run("/sbin/route", ["-n", "get", list.target])
            data.routeDevice = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                let words = line.split(whereSeparator: \.isWhitespace)
                return words.count == 2 && words[0] == "interface:" ? String(words[1]) : nil
            }.first
        case .latency:
            if let ip = IPv4.parse(list.target) { data.latency = await ping(ip) }
        case .service:
            guard let port = UInt16(list.port), let endpoint = NWEndpoint.Port(rawValue: port) else { break }
            (data.service, data.source) = await service(list.target, endpoint)
        }
        return data
    }

    static func interfaces(_ services: [NetworkService]) -> [DiagnosticInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var items: [DiagnosticInterface] = []
        for p in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = p.pointee
            guard entry.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP),
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let device = String(cString: entry.ifa_name)
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4.string(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
            let name = services.first { $0.device == device }?.name ?? (device.hasPrefix("utun") ? "Tunnel" : device)
            items.append(.init(device, ip, name))
        }
        return items
    }

    // 系統解析器可能晚於期限才返回。Stream 結束後忽略遲到的結果。
    private static func resolve(_ name: String) async -> [String]? {
        let stream = AsyncStream<[String]> { output in
            DispatchQueue.global(qos: .utility).async {
                guard DeviceGate.shared.online else { return output.finish() }
                var hints = addrinfo()
                hints.ai_family = AF_INET
                hints.ai_socktype = SOCK_STREAM
                var head: UnsafeMutablePointer<addrinfo>?
                var answers = Set<String>()
                if getaddrinfo(name, nil, &hints, &head) == 0, let head {
                    defer { freeaddrinfo(head) }
                    for p in sequence(first: head, next: { $0.pointee.ai_next }) {
                        guard let address = p.pointee.ai_addr else { continue }
                        let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                        answers.insert(IPv4.string(UInt32(bigEndian: value)))
                    }
                }
                output.yield(answers.sorted())
                output.finish()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { output.finish() }
        }
        for await answers in stream { return answers }
        return nil
    }

    private static func ping(_ ip: UInt32) async -> Double? {
        let (stream, output) = AsyncStream<PingSample>.makeStream()
        let monitor = PingMonitor(interval: 65, timeout: 2) { _, sample in
            output.yield(sample)
            output.finish()
        }
        monitor.set(targets: [ip])
        monitor.start()
        defer { monitor.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.2) { output.finish() }
        for await sample in stream { return sample.rtt }
        return nil
    }

    private static func service(_ ip: String, _ port: NWEndpoint.Port) async -> (DiagnosticStatus, String?) {
        let conn = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .tcp)
        let (stream, output) = AsyncStream<(DiagnosticStatus, String?)>.makeStream()
        conn.stateUpdateHandler = { [weak conn] state in
            switch state {
            case .ready:
                var source: String?
                if case .hostPort(.ipv4(let local), _) = conn?.currentPath?.localEndpoint {
                    source = local.debugDescription
                }
                output.yield((.passed, source))
            case .failed(.posix(.ETIMEDOUT)): output.yield((.timeout, nil))
            case .failed, .waiting(.posix(.ECONNREFUSED)): output.yield((.failed, nil))
            default: return
            }
            output.finish()
        }
        guard DeviceGate.shared.ifOnline({ conn.start(queue: .global(qos: .utility)) }) != nil else { return (.cancelled, nil) }
        defer { conn.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { output.finish() }
        for await response in stream { return response }
        return (.timeout, nil)
    }
}
