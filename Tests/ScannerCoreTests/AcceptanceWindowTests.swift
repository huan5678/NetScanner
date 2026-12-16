import Foundation
import Testing
@testable import ScannerCore

private func t(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }
private func range(_ a: Int, _ b: Int) -> DateInterval { DateInterval(start: t(a), end: t(b)) }
private let site = Site(id: "window", name: "QA")

@Test func acceptanceWindowLossBoundaryAndMasking() throws {
    var h = QualityHistory()
    for i in 0...1000 {
        let lost = (910..<915).contains(i) || i == 1000
        h.record(1, sample: .init(t: t(i), rtt: lost ? nil : 4), state: .ok, interval: 1)
        h.record(2, sample: .init(t: t(i), rtt: 1), state: .ok, interval: 1)
    }
    let input = ReportInput(site: site, snapshots: [], evidence: [], history: h)
    var d = input.initial()
    d.sections = [.quality]
    d.start = t(900)
    d.end = t(1000)
    let report = AcceptanceReport(input, d)
    let first = try #require(report.timelines.first?.result)
    #expect(first.loss == 5 && first.average == 4 && first.longest == 5)
    #expect(first.count == 100 && first.coverage == 100)
    #expect(report.checks.map(\.verdict) == [.fail, .pass])
    #expect(h.result(for: 1, in: range(0,1000)).loss == 0.5)
    d.qualityIPs.remove(1)
    let excluded = AcceptanceReport(input, d)
    #expect(excluded.overall == .pass && excluded.timelines.count == 1)
    #expect(!excluded.timelines[0].source.contains("0.0.0.2"))
    #expect(!excluded.tables.flatMap(\.rows).flatMap { $0 }.joined().contains("0.0.0.1"))
    d.qualityIPs = []
    #expect(AcceptanceReport(input,d).overall == .missing)
}

@Test func acceptanceWindowSleepAndZero() {
    var h = QualityHistory()
    for i in stride(from: 0, to: 3600, by: 5) {
        if i == 1200 { h.interrupt("sleep", at: t(i), gap: .sleep) }
        if (1200..<1680).contains(i) { continue }
        h.record(1, sample: .init(t: t(i), rtt: 1), state: .ok, interval: 5)
    }
    let r = h.result(for: 1, in: range(0,3600))
    var d = ReportDraft()
    #expect(r.covered == 3120 && r.loss == 0 && r.count == 624)
    #expect(r.segments.map(\.band) == [.reply,.sleep,.reply])
    #expect(r.verdict(d) == .missing)
    d.minCoverage = 85
    #expect(r.verdict(d) == .pass)
    let empty = h.result(for: 1, in: range(1240,1300))
    #expect(empty.loss == nil && empty.average == nil && empty.verdict(d) == .missing)
    #expect(empty.segments.first?.band == .sleep)
}

@Test func acceptanceWindowGapsAndIntervals() throws {
    var h = QualityHistory()
    h.record(1, sample: .init(t: t(0), rtt: nil), state: .warn, interval: 5)
    h.interrupt("", at: t(3), gap: .pause)
    h.interrupt("", at: t(6), gap: .inactive)
    h.interrupt("", at: t(9))
    for i in 12..<16 { h.record(1, sample: .init(t: t(i), rtt: nil), state: .warn, interval: 1) }
    h.record(1, sample: .init(t: t(16), rtt: 22), state: .ok, interval: 2)
    let data = try JSONEncoder().encode(h)
    let r = try JSONDecoder().decode(QualityHistory.self, from: data).result(for: 1, in: range(0,18))
    #expect(r.segments.map(\.band) == [.timeout,.pause,.inactive,.unsampled,.timeout,.reply])
    #expect(r.covered == 9 && r.longest == 4 && r.average == 22)
    #expect(r.segments.compactMap(\.interval) == [5,1,2])
    var d = ReportDraft()
    d.minSamples = 6
    d.minCoverage = 50
    d.lossLimit = 90
    d.maxOutage = 3
    #expect(r.verdict(d) == .fail)
    d.maxOutage = 4
    d.maxLatency = 21
    #expect(r.verdict(d) == .fail)
    d.maxLatency = 22
    #expect(r.verdict(d) == .pass)
}

@Test func acceptanceWindowLegacyDoesNotProrate() throws {
    var h = QualityHistory()
    for i in 0..<100 { h.record(1, sample: .init(t: t(i), rtt: 3), state: .ok, interval: 1) }
    h.blocks = nil
    let old = String(decoding: try JSONEncoder().encode(h), as: UTF8.self).replacingOccurrences(of: "\"precise\":true", with: "\"old\":true")
    var restored = try JSONDecoder().decode(QualityHistory.self, from: Data(old.utf8))
    let full = restored.result(for: 1, in: range(0,100))
    #expect(full.count == 100 && full.loss == 0)
    restored.record(1, sample: .init(t: t(100), rtt: 1), state: .ok, interval: 1)
    let clipped = restored.result(for: 1, in: range(40,101))
    #expect(clipped.count == 1 && clipped.legacyExcluded && clipped.average == 1)
    #expect(clipped.verdict(ReportDraft()) == .missing)
}

@Test func acceptanceWindowZoneAndMidnight() throws {
    var h = QualityHistory()
    for i in 86340..<86460 { h.record(1, sample: .init(t: t(i), rtt: 3), state: .ok, interval: 1) }
    let input = ReportInput(site: site, snapshots: [], evidence: [], history: h)
    var d = input.initial()
    d.sections = [.quality]
    d.zone = try #require(TimeZone(identifier: "UTC"))
    let utc = AcceptanceReport(input,d)
    d.zone = try #require(TimeZone(identifier: "Asia/Taipei"))
    let local = AcceptanceReport(input,d)
    #expect(utc.checks[0].source != local.checks[0].source)
    #expect(utc.checks[0].measured == local.checks[0].measured)
    #expect(utc.timelines[0].result.count == 120)
    d.end = d.start
    #expect(!d.validWindow && AcceptanceReport(input,d).overall == .missing)
}

@Test func acceptanceWindowArchiveAndRetention() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("QA.json")
    var h = QualityHistory()
    for i in 0..<86400 {
        h.record(1, sample: .init(t: t(i), rtt: 4), state: .ok, interval: 1)
    }
    try h.save(to: url)
    let start = ContinuousClock.now
    var restored = try QualityHistory.load(from: url)
    let full = restored.result(for: 1, in: range(0,86400))
    #expect(full.count == 86400 && full.segments.count == 1)
    let files = try FileManager.default.contentsOfDirectory(at: url.appendingPathExtension("samples"), includingPropertiesForKeys: nil)
    let bytes = try (files + [url]).reduce(0) { try $0 + Data(contentsOf: $1).count }
    print("archive bytes \(bytes), load + analysis \(start.duration(to: .now))")
    #expect(bytes < 1_200_000)
    restored.trim(before: t(86000))
    try restored.save(to: url)
    let trimmed = try QualityHistory.load(from: url)
    #expect(trimmed.result(for: 1, in: range(0,86400)).count == 400)
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.appendingPathExtension("samples").path).isEmpty)
}

@Test func acceptanceWindowLateTimeoutPreservesOrder() {
    var delivery = PingDelivery()
    var order: [PingSample] = []
    delivery.sent(1, at: t(0))
    delivery.sent(1, at: t(1))
    delivery.sent(2, at: t(1))
    delivery.finish(1, .init(t: t(1), rtt: 10, interval: 2)) { _, sample in order.append(sample) }
    #expect(order.isEmpty)
    delivery.finish(2, .init(t: t(1), rtt: 4, interval: 1)) { _, sample in order.append(sample) }
    #expect(order.count == 1)
    delivery.finish(1, .init(t: t(0), rtt: nil, interval: 1)) { _, sample in order.append(sample) }
    #expect(order.map(\.rtt) == [4, nil, 10])
    #expect(order.map(\.interval) == [1,1,2])
}
