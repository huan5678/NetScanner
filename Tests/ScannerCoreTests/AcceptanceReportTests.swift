import Foundation
import Testing
@testable import ScannerCore

private let reportSite = Site(id: "test-report", name: "Plant")
private let reportDate = Date(timeIntervalSince1970: 1800000000)
private func scan(_ count: Int, _ delta: Double, cancelled: Bool = false) -> ScanSnapshot {
    let hosts = (0..<count).map { i in
        var host = ScanHost(ipValue: UInt32(0xc0a80101 + i))
        host.name = "station-\(i).test"
        host.mac = String(format: "02:FA:00:00:00:%02X", i)
        return SnapshotHost(host, alias: "測試機\(i)")
    }
    return ScanSnapshot(siteID: reportSite.id, name: "scan", time: reportDate.addingTimeInterval(delta),
                        targets: [0xc0a80101,0xc0a80102], ports: [443], observed: hosts, cancelled: cancelled)
}

@Test func reportNoMissingPass() {
    let input = ReportInput(site: reportSite, snapshots: [scan(2,0)], evidence: [], history: .init())
    var draft = input.initial()
    var report = AcceptanceReport(input, draft)
    #expect(report.count(.pass) == 1)
    #expect(report.count(.missing) == 5 && report.overall == .missing)
    draft.sections = [.inventory, .changes]
    draft.minDevices = 3
    report = AcceptanceReport(input,draft)
    #expect(report.count(.fail) == 1 && report.overall == .fail)
    let partial = ReportInput(site: reportSite, snapshots: [scan(2,0),scan(1,1,cancelled:true)], evidence: [], history: .init())
    #expect(AcceptanceReport(partial, partial.initial()).count(.pass) == 0)
}

@Test func reportDiffAndExplicitChecks() {
    let input = ReportInput(site: reportSite, snapshots: [scan(1,1),scan(2,0)], evidence: [], history: .init())
    var d = input.initial()
    d.sections = [.changes]
    #expect(AcceptanceReport(input,d).overall == .fail)
    d.maxMissing = 1
    #expect(AcceptanceReport(input,d).overall == .pass)
    var item = ManualCheck()
    item.verdict = .pass
    d.manual = [item]
    #expect(AcceptanceReport(input,d).overall == .missing)
    d.before = d.after
    #expect(AcceptanceReport(input,d).count(.missing) == 2)
}

@Test func reportMasksBeforeRendering() {
    let input = ReportInput(site: reportSite, snapshots: [scan(2,0)], evidence: [], history: .init())
    var draft = input.initial()
    draft.engineer = "Inspector XYZ"
    draft.masks.insert(.engineer)
    draft.note = "控制站 測試機1 STATION-1.test 192.168.1.2 02-FA-00-00-00-01 Inspector XYZ"
    let report = AcceptanceReport(input,draft)
    let all = report.tables.flatMap(\.rows).flatMap { $0 }.joined() + report.engineer + report.note
    for token in ["測試機","STATION-","192.168.","02:FA","02-FA","Inspector"] {
        #expect(!all.contains(token))
    }
    #expect(all.contains("控制站"))
    draft.masks = []
    #expect(AcceptanceReport(input,draft).note == draft.note)
}

@Test func reportSavedEvidenceIsolation() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = EvidenceArchive(base: folder,siteID: reportSite.id)
    let other = EvidenceArchive(base: folder,siteID: "other")
    let entry = ReportEvidence(siteID: reportSite.id,kind: .modbus,source: "192.168.1.1",time: reportDate,
                               readings: [.init("100 線電壓",value: 230.5,unit:"V",time:reportDate)])
    try archive.save(entry)
    #expect(throws: SnapshotError.self) { try other.save(entry) }
    #expect(try other.load().isEmpty)
    let input = ReportInput(site: reportSite, snapshots: [], evidence: try archive.load(), history: .init())
    var d = input.initial()
    d.sections = [.modbus]
    let report = AcceptanceReport(input,d)
    #expect(report.overall == .pass && report.checks[0].measured == "230.5 V")
    #expect(report.tables[0].rows[0][2] == report.checks[0].measured)
    d.upper = 230
    #expect(AcceptanceReport(input,d).overall == .fail)
}

@Test func reportQualityAndPartialMetrics() {
    var history = QualityHistory()
    history.record(1, sample: PingSample(t: reportDate,rtt: 1),state: .ok,interval: 1)
    history.record(1, sample: PingSample(t: reportDate.addingTimeInterval(1),rtt: nil),state: .warn,interval: 1)
    let samples = [ReportEvidence(siteID: reportSite.id,kind: .traffic,source: "IF",time: reportDate,
                                  readings: [.init("1",value: 0,time: reportDate),.init("2",value: nil,time: reportDate)]),
                   ReportEvidence(siteID: reportSite.id,kind: .diagnostics,source: "target",time: reportDate,
                                  readings: [.init("DNS",value: 0,status:.skipped,time: reportDate)])]
    let input = ReportInput(site: reportSite,snapshots: [], evidence: samples, history: history)
    var d = input.initial()
    d.sections = [.traffic,.quality,.diagnostics]
    let report = AcceptanceReport(input,d)
    #expect(report.count(.missing) == 2 && report.count(.fail) == 1)
    d.lossLimit = 50
    #expect(AcceptanceReport(input,d).count(.pass) == 1)
}
