import Darwin
import Foundation
import Observation

public struct AddressSnapshot: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public let addresses: Set<DeviceAddress>
    public let observed: Date
    public let confirmed: Bool
    public init(id: UUID, addresses: Set<DeviceAddress>, observed: Date, confirmed: Bool) {
        self.id = id
        self.addresses = addresses
        self.observed = observed
        self.confirmed = confirmed
    }
    public var text: String { addresses.map(\.description).sorted().joined(separator: "\n") }

    public struct Change: Identifiable, Sendable {
        public let id: UUID
        public let before: AddressSnapshot?
        public let after: AddressSnapshot?
        public var title: String {
            guard before?.confirmed == true, after?.confirmed == true else { return String(localized: "待確認") }
            return before?.addresses == after?.addresses ? String(localized: "符合") : String(localized: "同一設備換址")
        }
    }

    public static func compare(_ a: ScanSnapshot, _ b: ScanSnapshot) -> [Change]? {
        guard a.siteID == b.siteID, a.id != b.id, let left = a.addressLinks, let right = b.addressLinks else { return nil }
        let old = Dictionary(grouping: left, by: \.id)
        let new = Dictionary(grouping: right, by: \.id)
        return Set(old.keys).union(new.keys).sorted { $0.uuidString < $1.uuidString }.map {
            Change(id: $0, before: old[$0]?.count == 1 ? old[$0]?.first : nil, after: new[$0]?.count == 1 ? new[$0]?.first : nil)
        }
    }
}

extension Asset {
    public var activeLinks: [AssetLink] {
        var seen = Set<DeviceAddress>()
        var interfaces = Set<String>()
        return links.filter { link in
            let e = link.evidence
            guard link.replacedBy == nil, seen.insert(e.address).inserted else { return false }
            if e.address.family == .v4, e.source == .snapshot, let mac = e.mac { return interfaces.insert(mac).inserted }
            return true
        }
    }
    public var addressSnapshot: AddressSnapshot? {
        let active = activeLinks
        guard active.contains(where: { $0.evidence.address.family == .v6 }),
              let time = active.map(\.evidence.observed).max() else { return nil }
        return .init(id: id, addresses: Set(active.map(\.evidence.address)), observed: time, confirmed: !active.contains(where: \.candidate))
    }
}

public enum Reachability: String, Codable, Sendable {
    case reply, timeout, noRoute, invalidInterface, unavailable
    public var title: String {
        switch self {
        case .reply: String(localized: "有回應")
        case .timeout: String(localized: "逾時")
        case .noRoute: String(localized: "無有效路徑")
        case .invalidInterface: String(localized: "介面無效")
        case .unavailable: String(localized: "未取樣")
        }
    }
}

public struct AddressReading: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let siteID: String
    public let asset: UUID
    public let address: DeviceAddress
    public let time: Date
    public let route: String?
    public let gateway: String?
    public let status: Reachability
    public let latency: Double?

    public init(siteID: String, asset: UUID, address: DeviceAddress, time: Date, route: String? = nil,
                gateway: String? = nil, latency: Double? = nil, status: Reachability) {
        id = UUID()
        self.siteID = siteID
        self.asset = asset
        self.address = address
        self.time = time
        self.route = route
        self.gateway = route == nil ? nil : gateway
        if status == .reply {
            if let route, !route.isEmpty, address.scope == nil || address.scope == route,
               let latency, latency.isFinite, latency >= 0 {
                self.latency = latency
                self.status = .reply
            } else { self.latency = nil; self.status = .unavailable }
        } else { self.latency = nil; self.status = status }
    }

    public var family: String { address.family == .v6 ? "IPv6" : "IPv4" }
    public var result: String { latency.map { WindowResult.format($0) + " ms" } ?? status.title }
    public func source(mask: Bool) -> String {
        mask ? family + " · •••" : [family, address.description, route, gateway].compactMap { $0 }.joined(separator: " · ")
    }

    public static func csv(_ readings: [Self], mask: Bool) -> [[String]] {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let ids = Set(readings.map(\.asset)).sorted { $0.uuidString < $1.uuidString }
        let numbers = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1,$0+1) })
        let header = [String(localized: "設備"), String(localized: "採樣時間"), String(localized: "來源"),
                      String(localized: "狀態"),"ms"]
        return [header] + readings.map { item in
            let id = mask ? "#\(numbers[item.asset] ?? 0)" : item.asset.uuidString
            return [id, f.string(from: item.time), item.source(mask: mask), item.status.title, item.latency.map { String($0) } ?? ""]
        }
    }
}

public struct AddressStats: Sendable {
    public let confirmed: Int
    public let missing: Int
    public let loss: Double?
    public let mean: Double?
    public init(_ readings: [AddressReading]) {
        let values = readings.compactMap(\.latency)
        let timeouts = readings.filter { $0.status == .timeout }.count
        confirmed = values.count + timeouts
        missing = readings.count - confirmed
        loss = confirmed == 0 ? nil : Double(timeouts)*100/Double(confirmed)
        mean = values.isEmpty ? nil : values.reduce(0,+)/Double(values.count)
    }
}

extension DeviceAddress {
    public var singleTarget: Bool {
        if let v4 = IPv4.parse(literal) { return v4 >> 24 > 0 && v4 >> 24 < 224 }
        return literal != "::" && !literal.hasPrefix("ff") && !literal.hasPrefix("::ffff:")
    }
}

public enum TargetDiagnostic {
    public static func path(_ output: String, for address: DeviceAddress) -> (interface: String, gateway: String?)? {
        var fields = [String:String]()
        for line in output.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: ":",maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        guard let name = fields["interface"], !name.isEmpty, address.scope == nil || address.scope == name,
              let flags = fields["flags"], flags.contains("UP"), !flags.contains("REJECT"), !flags.contains("BLACKHOLE") else { return nil }
        return (name,fields["gateway"])
    }

    public static func milliseconds(_ output: String) -> Double? {
        for line in output.split(whereSeparator: \.isNewline) where line.contains("bytes from") {
            guard let start = line.range(of: "time=")?.upperBound,
                  let value = line[start...].split(separator: " ").first.flatMap({ Double($0) }),
                  value.isFinite && value >= 0 else { continue }
            return value
        }
        return nil
    }

    /// A single user-selected numeric target. Never resolve names, enumerate a prefix or change routes.
    public static func measure(_ address: DeviceAddress, siteID: String, asset: UUID) async -> AddressReading {
        let t = Date()
        func missing(_ status: Reachability) -> AddressReading {
            AddressReading(siteID: siteID,asset:asset,address:address,time:t,status:status)
        }
        guard address.singleTarget, !Task.isCancelled, DeviceGate.shared.online else { return missing(.unavailable) }
        if let scope = address.scope, if_nametoindex(scope) == 0 { return missing(.invalidInterface) }
        let v6 = address.family == .v6
        let args = ["-n","get",v6 ? "-inet6" : "-inet",address.description]
        let route = await NetScan.run("/sbin/route",args)
        guard let path = path(route, for: address) else { return missing(.noRoute) }
        guard !Task.isCancelled, DeviceGate.shared.online else { return missing(.unavailable) }
        let probe = SingleEcho(target: address)
        let response = await withTaskCancellationHandler {
            await probe.run()
        } onCancel: { probe.stop() }
        guard !Task.isCancelled else { return missing(.unavailable) }
        let value = milliseconds(response)
        let timeout = probe.didTimeOut || response.contains("1 packets transmitted") || response.contains("1 packet transmitted")
        let status: Reachability = value != nil ? .reply : timeout ? .timeout : .unavailable
        return AddressReading(siteID:siteID,asset:asset,address:address,time:t,route:path.interface,
                              gateway:path.gateway,latency:value,status:status)
    }

    private final class SingleEcho: @unchecked Sendable {
        let process = Process()
        let pipe = Pipe()
        let lock = NSLock()
        private var cancelled = false
        private var expired = false
        var didTimeOut: Bool { lock.withLock { expired } }
        init(target: DeviceAddress) {
            process.executableURL = URL(fileURLWithPath: target.family == .v6 ? "/sbin/ping6" : "/sbin/ping")
            process.arguments = ["-n","-c","1",target.description]
            process.environment = ["LC_ALL":"C","PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        }

        func run() async -> String {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { [self] in
                    let started = lock.withLock {
                        guard !cancelled, DeviceGate.shared.online else { return false }
                        do { try process.run(); return true } catch { return false }
                    }
                    guard started else { return continuation.resume(returning: "") }
                    DispatchQueue.global().asyncAfter(deadline:.now()+3) { [weak self] in self?.stop(timeout: true) }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let text = String(decoding:data,as:UTF8.self)
                    continuation.resume(returning: text)
                }
            }
        }
        func stop(timeout: Bool = false) {
            lock.withLock {
                cancelled = true
                if process.isRunning { expired = timeout; process.terminate() }
            }
        }
    }
}

@MainActor @Observable public final class AddressHistory {
    public let siteID: String
    public private(set) var readings: [AddressReading] = []
    public private(set) var running = false
    public var error = ""
    private let store: SiteFile<[AddressReading]>
    private var task: Task<Void,Never>?
    private var generation = UUID()
    private var blocked = false

    public init(siteID: String, base: URL) {
        self.siteID = siteID
        store = SiteFile(base: base, siteID: siteID, name:"address-history")
        do { readings = try store.load()?.filter { $0.siteID == siteID } ?? [] }
        catch { self.error = error.localizedDescription; blocked = true }
    }

    public func append(_ sample: AddressReading) {
        guard sample.siteID == siteID, !blocked else { return }
        let next = Array(readings.suffix(9999)) + [sample]
        do { try store.save(next); readings = next }
        catch { self.error = error.localizedDescription }
    }

    public func start(_ address: DeviceAddress, asset: UUID, policy: SitePolicy, repeatChecks: Bool,
                      probe: @escaping @Sendable (DeviceAddress,String,UUID) async -> AddressReading = { await TargetDiagnostic.measure($0,siteID:$1,asset:$2) }) {
        guard !running, !blocked, address.singleTarget, policy.siteID == siteID, policy.online else { return }
        let ticket = UUID()
        generation = ticket
        running = true
        task = Task { [weak self] in
            guard let self else { return }
            defer { if generation == ticket { running = false; task = nil } }
            repeat {
                guard generation == ticket, policy.online, !Task.isCancelled else { return }
                let result = await probe(address,siteID,asset)
                guard generation == ticket, policy.online, !Task.isCancelled, result.address == address, result.asset == asset else { return }
                append(result)
                if !repeatChecks || result.status == .noRoute || result.status == .invalidInterface { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            } while !Task.isCancelled
        }
    }

    public func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        running = false
    }
}

extension DeviceAddress {
    private static let candidates = try! NSRegularExpression(pattern: #"(?i)[0-9a-f:.]+(?:%[a-z0-9._-]+)?"#)

    /// Validate numeric candidates before masking, so a time such as 14:02:30 stays readable.
    public static func maskIPv6(_ input: String) -> String {
        var output = input
        for hit in candidates.matches(in: input, range: NSRange(input.startIndex...,in: input)).reversed() {
            guard let range = Range(hit.range, in: output) else { continue }
            let token = String(output[range])
            let literal = String(token.prefix { $0 != "%" }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard literal.contains(":") else { continue }
            var bytes = in6_addr()
            if inet_pton(AF_INET6,literal,&bytes) == 1 || literal.contains("::") || literal.filter({ $0 == ":" }).count >= 7 {
                output.replaceSubrange(range, with: "•••")
            }
        }
        return output
    }
}
