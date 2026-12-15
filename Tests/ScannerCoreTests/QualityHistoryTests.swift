import Foundation
import Testing
@testable import ScannerCore

private func t(_ s: Int) -> Date { Date(timeIntervalSince1970: Double(s)) }

private func sample(_ s: Int, _ up: Bool = true) -> PingSample {
    PingSample(t: t(s), rtt: up ? 2 : nil)
}

@Test func qualityHistoryExcludesGaps() throws {
    var h = QualityHistory()
    for i in 0...10 { h.record(1, sample: sample(i), state: .ok, interval: 1) }
    h.interrupt("sleep", at: t(10))
    for i in 11...20 { h.record(1, sample: sample(i, false), state: .down, interval: 1) }
    h.interrupt("paused", at: t(20))
    for i in 30...40 { h.record(1, sample: sample(i), state: .ok, interval: 1) }
    // 未收到暫停事件也不能跨越沒有取樣的時間。
    for i in 70...80 { h.record(1, sample: sample(i), state: .ok, interval: 1) }
    let range = DateInterval(start: t(0), end: t(80))
    let spans = try #require(h.spans[1])
    #expect(spans.count == 4)
    #expect(spans.reduce(0) { $0 + $1.duration(in: range) } == 39)
    #expect(spans[1].duration(in: range) == 9)
    #expect(h.groups(in: range).first?.members.first?.recovered == false)
    #expect(spans[0].average == 2)
    #expect(spans[0].duration(in: DateInterval(start: t(8), end: t(15))) == 2)
}

@Test func qualityGroupKeepsRemainingOutage() throws {
    var h = QualityHistory()
    var batch = QualityBatch()
    let important: Set<UInt32> = [1,2,3]
    var timers = 0
    for i in 0...60 {
        for ip: UInt32 in 1...4 {
            let down = i >= 10 && (ip == 3 || i < 24)
            if h.record(ip, sample: sample(i, !down), state: down ? .down : .ok, interval: 1),
               batch.add(ip, enabled: important) { timers += 1 }
        }
    }
    #expect(timers == 1)
    #expect(batch.drain(enabled: important) == [1,2,3])
    #expect(batch.drain(enabled: important).isEmpty)
    let groups = h.groups(in: .init(start: t(0), end: t(60)))
    #expect(groups.count == 1)
    let group = try #require(groups.first)
    #expect(group.members.count == 4)
    #expect(group.members.filter { !$0.recovered }.map(\.ip) == [3])
    #expect(group.members.first { $0.ip == 3 }?.end == t(60))
    #expect(group.members.first { $0.ip == 2 }?.end == t(24))
}

@Test func qualityRestartRetentionAndNotes() throws {
    var h = QualityHistory()
    h.route("en0", at: t(0))
    h.route("en0", at: t(1))
    h.route("en5", at: t(8))
    h.note("  現場確認  ", at: t(8), ip: 1)
    h.interrupt("pause", at: t(0))
    for i in 0...10 { h.record(1, sample: sample(i), state: .ok, interval: 1) }
    #expect(h.routes.count == 2)
    let data = try JSONEncoder().encode(h)
    var restored = try JSONDecoder().decode(QualityHistory.self, from: data)
    restored.record(1, sample: sample(11), state: .ok, interval: 1)
    #expect(restored.spans[1]?.count == 2)
    restored.trim(before: t(5))
    #expect(restored.breaks.isEmpty && restored.routes.count == 1)
    #expect(restored.notes.first?.text == "現場確認")
    #expect(restored.spans[1]?.first?.start == t(5))
    restored.trim(before: t(12))
    #expect(restored.spans.isEmpty && restored.routes.isEmpty && restored.notes.isEmpty)
}

@Test func qualityIgnoresLateSamples() {
    var h = QualityHistory()
    h.record(1, sample: sample(5), state: .ok, interval: 1)
    let entered = h.record(1, sample: sample(4,false), state: .down, interval: 1)
    #expect(!entered)
    #expect(h.spans[1]?.last?.state == .ok)
}
