import Foundation

/// 用 macOS 內建的 traceroute 追路徑。它是 setuid root，所以 App 不需要管理員權限。
public enum Traceroute {
    /// 一輪裡的一跳：沒有回應時 ip 和 ms 都是 nil
    public struct Hop: Equatable, Sendable {
        public let n: Int
        public let ip: String?
        public let ms: Double?
        public init(n: Int, ip: String?, ms: Double?) { self.n = n; self.ip = ip; self.ms = ms }
    }

    public static let path = "/usr/sbin/traceroute"

    /// 每跳只送 1 個封包（-q 1），名稱自己反查（-n），不讓 DNS 拖慢每一輪
    public static func arguments(target: String, wait: Int, maxHops: Int) -> [String] {
        ["-n", "-q", "1", "-w", String(wait), "-m", String(maxHops), target]
    }

    /// ` 1  192.168.1.1  1.234 ms`、` 4  *`、` 3  10.0.0.1  2.1 ms !H`；標題與錯誤行略過
    public static func parse(_ output: String) -> [Hop] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let w = line.split(separator: " ")
            guard w.count >= 2, let n = Int(w[0]) else { return nil }
            if w[1] == "*" { return Hop(n: n, ip: nil, ms: nil) }
            guard IPv4.parse(String(w[1])) != nil else { return nil }
            let ms = w.count >= 4 && w[3] == "ms" ? Double(w[2]) : nil
            return Hop(n: n, ip: String(w[1]), ms: ms)
        }
    }

    /// 跑一輪；工作被取消時結束 traceroute，回傳到目前為止的結果
    public static func run(target: String, wait: Int, maxHops: Int) async -> [Hop] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments(target: target, wait: wait, maxHops: maxHops)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        let box = ProcessBox(p)
        let out: String = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                Thread.detachNewThread {
                    guard DeviceGate.shared.online else { return c.resume(returning: "") }
                    do { guard try box.start() else { return c.resume(returning: "") } } catch { return c.resume(returning: "") }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    box.process.waitUntilExit()
                    c.resume(returning: String(decoding: data, as: UTF8.self))
                }
            }
        } onCancel: {
            box.terminate()
        }
        return parse(out)
    }

    private final class ProcessBox: @unchecked Sendable {
        let process: Process
        init(_ p: Process) { process = p }
        private let lock = NSLock()
        private var cancelled = false
        func start() throws -> Bool {
            try lock.withLock {
                guard !cancelled, DeviceGate.shared.online else { return false }
                try process.run()
                return true
            }
        }
        func terminate() {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }
}

/// 持續追蹤累積的每一輪結果，算出每一跳的掉封包與延遲
public struct TraceHistory: Sendable {
    public static let keep = 120

    public struct HopStats: Equatable, Sendable {
        public let n: Int
        public let ip: String?        // 最近一次有回應的位址
        public let samples: [Double?] // 每一輪的延遲；nil = 那一輪這跳沒回應
        public let loss: Double
        public let avg: Double?
        public let best: Double?
        public let worst: Double?
        public let median: Double?
        /// 從來沒回應過：通常是設備設定不回應 traceroute，不代表斷線
        public var silent: Bool { avg == nil }
    }

    public private(set) var rounds: [[Traceroute.Hop]] = []

    public init() {}

    public mutating func record(_ round: [Traceroute.Hop]) {
        guard !round.isEmpty else { return }
        rounds.append(round)
        if rounds.count > Self.keep { rounds.removeFirst(rounds.count - Self.keep) }
    }

    /// 以最近一輪的跳數為準；某一輪沒走到這一跳（路徑變短）就不算進這跳
    public func stats() -> [HopStats] {
        guard let count = rounds.last?.map(\.n).max(), count > 0 else { return [] }
        return (1...count).map { n in
            let hops = rounds.compactMap { r in r.first { $0.n == n } }
            let samples = hops.map(\.ms)
            let ok = samples.compactMap { $0 }.sorted()
            return HopStats(n: n, ip: hops.last { $0.ip != nil }?.ip, samples: samples,
                            loss: samples.isEmpty ? 0 : Double(samples.count - ok.count) / Double(samples.count),
                            avg: ok.isEmpty ? nil : ok.reduce(0, +) / Double(ok.count),
                            best: ok.first, worst: ok.last, median: ok.isEmpty ? nil : ok[ok.count / 2])
        }
    }

    /// 第一個「平均延遲比前一個有回應的跳多 threshold 毫秒以上」的跳
    public static func slowHop(_ stats: [HopStats], threshold: Double = 10) -> Int? {
        var prev = 0.0
        for s in stats {
            guard let avg = s.avg else { continue }
            if avg - prev >= threshold { return s.n }
            prev = avg
        }
        return nil
    }
}
