import Foundation
import Testing
@testable import ScannerCore

// NETSCAN_LONG_HISTORY=1 可重跑 30 天逐秒資料的容量與報告效能驗證。
@Test(.enabled(if: ProcessInfo.processInfo.environment["NETSCAN_LONG_HISTORY"] == "1"))
func longAcceptanceWindowBenchmark() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("QA.json")
    var h = QualityHistory()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let n = 86400 * 30
    for i in 0..<n {
        let t = start.addingTimeInterval(Double(i))
        h.record(1, sample: .init(t: t, rtt: i % 1000 == 0 ? nil : 8), state: .ok, interval: 1)
    }
    try h.save(to: url)
    let begin = ContinuousClock.now
    let restored = try QualityHistory.load(from: url)
    let input = ReportInput(site: Site(name: "QA"), snapshots: [], evidence: [], history: restored)
    var d = input.initial()
    d.sections = [.quality]
    d.start = start
    let report = AcceptanceReport(input,d)
    let elapsed = begin.duration(to: .now)
    let files = try FileManager.default.contentsOfDirectory(at: url.appendingPathExtension("samples"), includingPropertiesForKeys: nil)
    let bytes = try (files + [url]).reduce(0) { try $0 + Data(contentsOf: $1).count }
    print("BENCHMARK \(n) samples \(bytes) bytes load+report \(elapsed)")
    #expect(report.timelines.first?.result.count == n)
    #expect(report.timelines.first?.result.loss == 0.1)
}
