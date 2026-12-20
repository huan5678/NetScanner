import Foundation
import Testing
@testable import ScannerCore

private let inspectionSite = Site(id: Site.legacyID, name: "Plant")
private func project(_ count: Int = 7) -> InspectionProject {
    var p = InspectionProject(siteID: inspectionSite.id, name: "Line", client: "Client")
    for n in 1...count {
        p.devices.append(.init(name: "Motor-\(n)", ip: "192.0.2.\(n)", checks: Set(InspectionKind.allCases), rule: .init()))
    }
    return p
}

@Test func inspectionSummaryEvidenceAndCopy() throws {
    var p = project()
    for (i, task) in p.tasks.enumerated() where i < 26 {
        let status: InspectionStatus = i < 21 ? .pass : i < 23 ? .fail : .missing
        try p.record(.init(status: status, rule: task.rule), for: task.id)
    }
    #expect(InspectionStatus.allCases.map(p.count) == [21,2,3,2])
    let first = p.tasks[0]
    try p.record(.init(status: .pass, rule: first.rule, note: "Motor-1 / 192.0.2.1"), for: first.id)
    let input = ReportInput(site: inspectionSite, snapshots: [], evidence: [], history: .init(), inspection: p)
    let report = AcceptanceReport(input, p.draft)
    #expect(report.checks.count == 28 && report.overall == .fail)
    #expect(report.tables.first?.rows.count == 27)
    let text = report.tables.flatMap(\.rows).flatMap { $0 }.joined()
    #expect(!text.contains("Motor-1") && !text.contains("192.0.2.1"))
    #expect(text.contains(first.samples[0].id.uuidString))
    let copy = p.copy(name: "Next")
    #expect(copy.tasks.count == 28 && copy.count(.pending) == 28)
    #expect(Set(copy.tasks.map(\.id)).isDisjoint(with: Set(p.tasks.map(\.id))))
    #expect(copy.pending.count == 14 && !copy.interrupted)
    let other = ReportInput(site: Site(name: "Other"), snapshots: [], evidence: [], history: .init(), inspection: p)
    #expect(other.inspection == nil)
}

@Test func inspectionCSVConflictsAndCancellation() throws {
    let p = project(1)
    let csv = SiteCSV.encode([["site","ip","name"],["Plant","192.0.2.1","Known"],
                              ["Plant","192.0.2.2","=sample,\"test\""],["Other","192.0.2.3","Foreign"],
                              ["Plant","bad","Bad"],["Plant","192.0.2.4","Duplicate"],["Plant","192.0.2.4","Other"]])
    let preview = try InspectionImport.preview(csv, site: inspectionSite, existing: p.devices)
    #expect(preview.filter { $0.problem == nil }.map(\.name) == ["=sample,\"test\""])
    #expect(p.devices.count == 1)
    #expect(throws: Error.self) { try InspectionImport.preview("site,ip,name\nabc,\"open", site: inspectionSite, existing: []) }
}

private actor InspectionFixture {
    var sent: [UUID] = []
    func run(_ job: InspectionJob) async -> InspectionSample {
        sent.append(job.task)
        if sent.count == 2 { try? await Task.sleep(for: .seconds(10)) }
        return .init(status: .pass, rule: job.rule)
    }
}

@MainActor @Test func inspectionCancelReloadResume() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: key))
    defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: key) }
    let catalog = SiteCatalog(defaults: defaults)
    catalog.policy.set(.readOnly)
    var p = project(2)
    p.draft.engineer = "QA"
    p.draft.after = UUID()
    p.draft.manual = [ManualCheck()]
    let fake = InspectionFixture()
    let book = InspectionBook(site: inspectionSite, base: dir)
    book.add(p)
    book.run(p.pending, policy: catalog.policy) { await fake.run($0) }
    for _ in 0..<200 {
        if await fake.sent.count == 2 { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    book.cancel()
    let restored = InspectionBook(site: inspectionSite, base: dir)
    let current = try #require(restored.current)
    #expect(current.draft == p.draft && current.interrupted && current.count(.pass) == 1)
    #expect(current.pending.count == 3)
    restored.run(current.pending, policy: catalog.policy) { await fake.run($0) }
    for _ in 0..<200 where restored.running { try await Task.sleep(for: .milliseconds(5)) }
    let sent = await fake.sent
    #expect(sent.count == 5 && sent.filter { $0 == p.pending[0].task }.count == 1)
    #expect(restored.current?.interrupted == false && restored.current?.count(.pass) == 4)
    let other = InspectionBook(site: Site(name: "Other"), base: dir)
    other.add(p)
    #expect(other.state.projects.isEmpty)
    catalog.policy.set(.offline)
    restored.run([p.jobs[0]], policy: catalog.policy) { await fake.run($0) }
    #expect(!restored.running)
}

@Test func inspectionExistingServiceUsesNoDeviceWrite() async throws {
    let server = try FakeModbusServer()
    var rule = InspectionRule()
    rule.port = Int(server.port)
    let job = InspectionJob(project: UUID(), task: UUID(), ip: "127.0.0.1", kind: .service, rule: rule)
    let result = await job.measure()
    #expect(result.status == .pass && server.functions.isEmpty)
}
