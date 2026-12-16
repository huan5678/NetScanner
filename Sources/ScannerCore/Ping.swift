import Foundation

/// 一次 ping 的結果；rtt 為毫秒，nil 表示逾時（掉封包）
public struct PingSample: Equatable, Sendable {
    public let t: Date
    public let rtt: Double?
    public let interval: Double?
    public init(t: Date, rtt: Double?, interval: Double? = nil) {
        self.t = t
        self.rtt = rtt
        self.interval = interval
    }
}

/// 一段時間內的延遲統計；抖動是相鄰兩次都有回應時延遲差的平均
public struct PingStats: Equatable, Sendable {
    public var min: Double?, avg: Double?, max: Double?, jitter: Double?
    public var lossRate: Double
    public var count: Int

    public init(_ rtts: [Double?]) {
        let ok = rtts.compactMap { $0 }
        min = ok.min(); max = ok.max()
        avg = ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count)
        var sum = 0.0, n = 0
        for i in rtts.indices.dropFirst() { if let a = rtts[i - 1], let b = rtts[i] { sum += abs(b - a); n += 1 } }
        jitter = n == 0 ? nil : sum / Double(n)
        count = rtts.count
        lossRate = rtts.isEmpty ? 0 : Double(rtts.count - ok.count) / Double(rtts.count)
    }
}

public enum PingHealth: Sendable { case ok, warn, down }

extension PingHealth {
    /// 最近 10 秒全部沒回應（至少 3 次）＝斷線；視窗內掉封包超過 2%、抖動超過 5 ms 或最高超過 80 ms＝不穩
    public static func of(_ window: [PingSample], now: Date) -> PingHealth {
        let recent = window.filter { now.timeIntervalSince($0.t) < 10 }
        if recent.count >= 3, recent.allSatisfy({ $0.rtt == nil }) { return .down }
        let s = PingStats(window.map(\.rtt))
        if s.lossRate > 0.02 || (s.jitter ?? 0) > 5 || (s.max ?? 0) > 80 { return .warn }
        return .ok
    }
}

/// 時間色帶：把最近 span 秒切成 count 格
public enum PingBand: Sendable, Equatable {
    case empty, ok, warn, loss

    /// 一格裡有任何一次掉封包＝loss；最高延遲超過 warnMs＝warn
    public static func cells(_ samples: [PingSample], now: Date, span: TimeInterval = 300, count: Int = 60, warnMs: Double = 40) -> [PingBand] {
        var out = [PingBand](repeating: .empty, count: count)
        let width = span / Double(count)
        for s in samples {
            let age = now.timeIntervalSince(s.t)
            guard age >= 0, age < span else { continue }
            let i = count - 1 - Int(age / width)
            let v: PingBand = s.rtt == nil ? .loss : s.rtt! > warnMs ? .warn : .ok
            if v.rank > out[i].rank { out[i] = v }
        }
        return out
    }

    var rank: Int { switch self { case .empty: 0; case .ok: 1; case .warn: 2; case .loss: 3 } }
}

/// 持續 ping 多台主機：共用一個 ICMP datagram socket（macOS 免 root），每輪對每台各送一次，
/// 用序號對回是哪台、什麼時候送的；超過 timeout 沒回就記一次掉封包。
public final class PingMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [UInt32] = []
    private var interval: TimeInterval
    private var running = false
    private let timeout: TimeInterval
    private let onSample: @Sendable (UInt32, PingSample) -> Void

    public init(interval: TimeInterval = 1, timeout: TimeInterval = 2, onSample: @escaping @Sendable (UInt32, PingSample) -> Void) {
        self.interval = interval
        self.timeout = timeout
        self.onSample = onSample
    }

    public func set(targets: [UInt32]) { lock.withLock { self.targets = targets } }
    public func set(interval: TimeInterval) { lock.withLock { self.interval = interval } }

    public func start() {
        guard lock.withLock({ () -> Bool in defer { running = true }; return !running }) else { return }
        Thread.detachNewThread { [self] in loop() }
    }

    public func stop() { lock.withLock { running = false } }

    private func loop() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 50_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let ident = UInt16(truncatingIfNeeded: getpid() ^ 0x5A5A)
        var seq: UInt16 = 0
        var pending: [UInt16: (ip: UInt32, sent: Date, interval: Double)] = [:]
        // 先送的封包可能仍在等逾時，按送出順序交付，避免遲到的逾時被歷史紀錄丟棄。
        var delivery = PingDelivery()
        var buf = [UInt8](repeating: 0, count: 1500)
        var nextRound = Date()

        while lock.withLock({ running }) {
            let now = Date()
            if now >= nextRound {
                let (ips, iv) = lock.withLock { (targets, interval) }
                for ip in ips {
                    seq &+= 1
                    let sent = Date()
                    pending[seq] = (ip, sent, iv)
                    delivery.sent(ip, at: sent)
                    Self.sendEcho(fd, ip: ip, ident: ident, seq: seq)
                }
                nextRound = now.addingTimeInterval(iv)
            }
            // 收回覆
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            if n > 0 {
                let off = buf[0] >> 4 == 4 ? Int(buf[0] & 0x0F) * 4 : 0   // macOS 會附上 IP header
                if n >= off + 8, buf[off] == 0 {   // echo reply
                    let s = UInt16(buf[off + 6]) << 8 | UInt16(buf[off + 7])
                    let src = UInt32(bigEndian: from.sin_addr.s_addr)
                    // ponytail: 只比序號與來源，不比 identifier（datagram ICMP 可能改寫它）；同時掃描時序號撞到的機率很低
                    if let p = pending[s], p.ip == src {
                        pending[s] = nil
                        let reply = PingSample(t: p.sent, rtt: Date().timeIntervalSince(p.sent) * 1000, interval: p.interval)
                        delivery.finish(src, reply, onSample)
                    }
                }
            }
            // 逾時
            let cutoff = Date().addingTimeInterval(-timeout)
            for (s, p) in pending where p.sent < cutoff {
                pending[s] = nil
                delivery.finish(p.ip, PingSample(t: p.sent, rtt: nil, interval: p.interval), onSample)
            }
        }
    }

    private static func sendEcho(_ fd: Int32, ip: UInt32, ident: UInt16, seq: UInt16) {
        var pkt: [UInt8] = [8, 0, 0, 0, UInt8(ident >> 8), UInt8(ident & 255), UInt8(seq >> 8), UInt8(seq & 255)]
            + [UInt8](repeating: 0x42, count: 16)
        let ck = NetScan.checksum(pkt)
        pkt[2] = UInt8(ck >> 8); pkt[3] = UInt8(ck & 255)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: ip.bigEndian)
        _ = pkt.withUnsafeBytes { raw in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    DeviceGate.shared.ifOnline { sendto(fd, raw.baseAddress, raw.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
            }
        }
    }
}

/// 只等待同一設備較早送出的結果，避免跨設備互相阻塞。
struct PingDelivery {
    private var order: [UInt32: [Date]] = [:]
    private var completed: [UInt32: [Date: PingSample]] = [:]

    mutating func sent(_ ip: UInt32, at time: Date) {
        order[ip, default: []].append(time)
    }

    mutating func finish(_ ip: UInt32, _ sample: PingSample, _ deliver: (UInt32, PingSample) -> Void) {
        completed[ip, default: [:]][sample.t] = sample
        while let time = order[ip]?.first, let ready = completed[ip]?.removeValue(forKey: time) {
            order[ip]?.removeFirst()
            deliver(ip, ready)
        }
        if order[ip]?.isEmpty == true {
            order[ip] = nil
            completed[ip] = nil
        }
    }
}
