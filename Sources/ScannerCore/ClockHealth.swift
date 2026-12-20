import Foundation
import Observation

/// Positive offsets mean the source clock is ahead of the Mac. All durations are milliseconds.
public struct ClockReading: Identifiable, Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case synchronized, unsynchronized, unavailable, invalid, clockStep, denied
        public var title: String {
            switch self {
            case .synchronized: String(localized:"來源已同步")
            case .unsynchronized: String(localized:"來源未同步")
            case .unavailable: String(localized:"未收到回應")
            case .invalid: String(localized:"無效回應")
            case .clockStep: String(localized:"本機時間跳變")
            case .denied: String(localized:"來源拒絕請求")
            }
        }
    }
    public enum Verdict: String, Sendable {
        case pass, fail, uncertain, missing
        public var title: String {
            switch self {
            case .pass: String(localized:"符合")
            case .fail: String(localized:"超過門檻")
            case .uncertain: String(localized:"誤差跨越門檻")
            case .missing: String(localized:"無法判定")
            }
        }
    }
    public let id: UUID
    public let time: Date
    public let host: String
    public let threshold: Double
    public let status: Status
    public let stratum: Int?
    public let offset: Double?
    public let delay: Double?
    public let uncertainty: Double?
    public var verdict: Verdict {
        guard status == .synchronized, threshold > 0, let offset, let uncertainty else { return .missing }
        if abs(offset) - uncertainty > threshold { return .fail }
        return abs(offset) + uncertainty <= threshold ? .pass : .uncertain
    }

    init(host: String, threshold: Double, time: Date, status: Status,
         stratum: Int? = nil, offset: Double? = nil, delay: Double? = nil, uncertainty: Double? = nil) {
        id = UUID()
        self.host = host
        self.time = time
        self.threshold = threshold
        self.status = status
        self.stratum = stratum
        self.offset = offset
        self.delay = delay
        self.uncertainty = uncertainty
    }

    public static func csv(_ rows: [Self]) -> [[String]] {
        func number(_ value: Double?) -> String { value.map { String($0) } ?? "" }
        return [[String(localized:"時間"),String(localized:"時間來源"),String(localized:"來源減本機（ms）"),"RTT (ms)",
                 "± ms","Stratum",String(localized:"門檻")+" (ms)",String(localized:"同步狀態"),String(localized:"比較結果")]]
            + rows.map { r in
                [r.time.ISO8601Format(),r.host,number(r.offset),number(r.delay),number(r.uncertainty),
                 r.stratum.map(String.init) ?? "",number(r.threshold),r.status.title,r.verdict.title]
            }
    }

    #if QA
    public static func fixture(_ index: Int) -> Self {
        let valid = index != 5
        return Self(host:"time.example.test",threshold:10,time:Date().addingTimeInterval(Double(index-8)*64),
                    status:valid ? .synchronized : .unsynchronized,stratum:valid ? 2 : 16,
                    offset:valid ? [1.1,1.8,-4.2,-9.9,-12.5,0,-8,-5.6,-3.2][index] : nil,
                    delay:valid ? 1.8 : nil,uncertainty:valid ? 1.1 : nil)
    }
    #endif
}

enum ClockProtocol {
    static let fraction = 4_294_967_296.0
    static func stamp(_ time: Date) -> UInt64 {
        let seconds = time.timeIntervalSince1970 + 2_208_988_800
        let era = UInt32(truncatingIfNeeded:Int64(floor(seconds)))
        return UInt64(era) << 32 | UInt64((seconds-floor(seconds)) * fraction)
    }

    static func request(_ time: Date) -> Data {
        var bytes = Data(repeating:0,count:48)
        bytes[0] = 0x23
        bytes[2] = 6
        withUnsafeBytes(of:stamp(time).bigEndian) { bytes.replaceSubrange(40..<48,with:$0) }
        return bytes
    }

    static func evaluate(_ reply: ServiceDatagram.Reply, host: String, threshold: Double) -> ClockReading {
        let bytes = [UInt8](reply.data)
        let now = reply.received
        func reject(_ status: ClockReading.Status, _ stratum: Int? = nil) -> ClockReading {
            ClockReading(host:host,threshold:threshold,time:now,status:status,stratum:stratum)
        }
        guard bytes.count >= 48, bytes.count % 4 == 0, [3,4].contains((bytes[0] >> 3) & 7),
              bytes[0] & 7 == 4, threshold.isFinite, threshold > 0 else { return reject(.invalid) }
        func read(_ offset: Int, _ length: Int = 8) -> UInt64 {
            bytes[offset..<(offset+length)].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        let origin = stamp(reply.sent)
        guard read(24) == origin else { return reject(.invalid) }
        let stratum = Int(bytes[1])
        guard stratum != 0 else { return reject(.denied,0) }
        guard bytes[0] >> 6 != 3, stratum < 16 else { return reject(.unsynchronized,stratum) }
        let wall = now.timeIntervalSince(reply.sent)
        guard wall >= 0, abs(wall-reply.elapsed) <= 0.005 else { return reject(.clockStep,stratum) }
        let received = read(32), sent = read(40)
        guard received != 0, sent != 0 else { return reject(.invalid,stratum) }
        // Signed modular subtraction works on either side of the 2036 NTP era rollover.
        func delta(_ a: UInt64, _ b: UInt64) -> Double { Double(Int64(bitPattern:a &- b)) / fraction }
        let processing = delta(sent,received)
        guard processing >= 0, processing <= wall + 0.001 else { return reject(.invalid,stratum) }
        let rtt = max(0,wall-processing)
        let offset = (delta(received,origin) + delta(sent,stamp(now))) / 2
        let rootDelay = Double(Int32(bitPattern:UInt32(read(4,4)))) / 65536
        let dispersion = Double(read(8,4)) / 65536
        let precision = exp2(Double(Int8(bitPattern:bytes[3])))
        let bound = rtt/2 + max(rootDelay,0)/2 + dispersion + precision + abs(wall-reply.elapsed)
        return ClockReading(host:host,threshold:threshold,time:now,status:.synchronized,stratum:stratum,
                            offset:offset*1000,delay:rtt*1000,uncertainty:bound*1000)
    }

    static func measure(_ host: String, threshold: Double, port: UInt16 = 123, gate: DeviceGate = .shared) async -> ClockReading? {
        guard let permit = gate.readPermit, threshold.isFinite, (0.1...60000).contains(threshold),
              let request = ServiceDatagram(host:host,port:port,gate:gate) else { return nil }
        let response = await request.exchange { ClockProtocol.request($0) }
        guard !Task.isCancelled, gate.readPermit == permit else { return nil }
        guard let response else { return ClockReading(host:host,threshold:threshold,time:Date(),status:.unavailable) }
        return evaluate(response,host:host,threshold:threshold)
    }
}

@MainActor @Observable public final class ClockWatch {
    public var didMeasure: ((ClockReading) -> Void)?
    public let log: SiteRecord<[ClockReading]>
    public private(set) var active: String?
    public private(set) var repeating = false
    public private(set) var activeLimit = 10.0
    private var job: Task<Void,Never>?
    private var generation = UUID()
    public init(base: URL, siteID: String) {
        log = SiteRecord(base:base,siteID:siteID,name:"ntp",initial:[])
    }
    public func start(host: String, threshold: Double, repeatChecks: Bool) {
        guard active == nil, !log.blocked, ServiceHost.valid(host), DeviceGate.shared.online else { return }
        repeating = repeatChecks
        activeLimit = threshold
        active = host
        let token = generation
        job = Task { [weak self] in
            defer { if self?.generation == token { self?.active = nil } }
            repeat {
                guard let result = await ClockProtocol.measure(host,threshold:threshold),
                      self?.generation == token, !Task.isCancelled else { return }
                guard self?.log.change({ rows in
                    rows.append(result)
                    if rows.count > 5000 { rows.removeFirst(rows.count-5000) }
                }) == true else { return }
                self?.didMeasure?(result)
                guard repeatChecks, result.status != .denied else { return }
                do { try await Task.sleep(for:.seconds(64)) } catch { return }
            } while self != nil && self?.generation == token
        }
    }

    public func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        active = nil
    }
}
