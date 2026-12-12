import Foundation
import Testing
@testable import ScannerCore

@Test func pingStatsAndHealth() {
    let s = PingStats([2, 4, nil, 3, 9])
    #expect(s.min == 2 && s.max == 9 && s.avg == 4.5)
    #expect(s.jitter == 4)          // |4-2| 與 |9-3|，跳過掉封包前後
    #expect(s.lossRate == 0.2)

    let now = Date()
    func at(_ ago: Double, _ rtt: Double?) -> PingSample { PingSample(t: now.addingTimeInterval(-ago), rtt: rtt) }
    let steady = (0..<60).map { at(Double($0), 2) }
    #expect(PingHealth.of(steady, now: now) == .ok)
    #expect(PingHealth.of(steady + [at(30, 120)], now: now) == .warn)
    let gone = (0..<10).map { at(Double($0), nil) } + (10..<60).map { at(Double($0), 2) }
    #expect(PingHealth.of(gone, now: now) == .down)
}

@Test func pingBandBucketsByTime() {
    let now = Date()
    let samples = [
        PingSample(t: now.addingTimeInterval(-1), rtt: 3),     // 最後一格
        PingSample(t: now.addingTimeInterval(-2), rtt: nil),   // 同一格有掉封包 → loss
        PingSample(t: now.addingTimeInterval(-7), rtt: 60),    // 倒數第二格 → warn
        PingSample(t: now.addingTimeInterval(-400), rtt: 1),   // 超出範圍
    ]
    let cells = PingBand.cells(samples, now: now)
    #expect(cells.count == 60)
    #expect(cells[59] == .loss && cells[58] == .warn && cells[0] == .empty)
}

@Test func pingMonitorGetsLoopbackReplies() async throws {
    final class Box: @unchecked Sendable { let lock = NSLock(); var items: [PingSample] = [] }
    let got = Box()
    let m = PingMonitor(interval: 0.2) { ip, s in if ip == IPv4.parse("127.0.0.1") { got.lock.withLock { got.items.append(s) } } }
    m.set(targets: [IPv4.parse("127.0.0.1")!])
    m.start()
    try await Task.sleep(for: .seconds(1.2))
    m.stop()
    let samples = got.lock.withLock { got.items }
    #expect(samples.count >= 3)
    #expect(samples.allSatisfy { ($0.rtt ?? 999) < 100 })
}
