import Foundation
import Testing
@testable import ScannerCore

private func t(_ a: Int) -> Date { Date(timeIntervalSince1970: Double(a)) }

@Test func maintenanceOverlapSleepRestartAndRecovery() throws {
    var plan = MaintenanceSchedule()
    let enabled: Set<UInt32> = [1,2]
    let first = MaintenanceWindow(targets: [1,2,3], start: t(1), end: t(11), mode: .mute, reason: "Rack")
    let second = MaintenanceWindow(targets: [1], start: t(5), end: t(21), mode: .pause, reason: "Move")
    try plan.add(first)
    try plan.add(second)
    #expect(plan.advance(to: t(1), enabled: enabled) == [1,2,3])
    #expect(plan.monitored([1,2,3]) == [1,2,3])
    #expect(plan.advance(to: t(5), enabled: enabled) == [1])
    #expect(plan.monitored([1,2,3]) == [2,3])
    #expect(plan.advance(to: t(11), enabled: enabled) == [2,3])
    #expect(plan.waiting(2) && !plan.waiting(1) && !plan.waiting(3))
    let data = try JSONEncoder().encode(plan)
    var restored = try JSONDecoder().decode(MaintenanceSchedule.self, from: data)
    #expect(restored.advance(to: t(45), enabled: enabled) == [1])
    let recovered = restored.reminder(2, sample: .init(t: t(45), rtt: 0), down: false, enabled: enabled)
    #expect(!recovered)
    #expect(!restored.waiting(2))
    let stale = restored.reminder(1, sample: .init(t: t(9), rtt: nil), down: true, enabled: enabled)
    #expect(!stale)
    let firstAlert = restored.reminder(1, sample: .init(t: t(45), rtt: nil), down: true, enabled: enabled)
    #expect(firstAlert)
    let repeated = restored.reminder(1, sample: .init(t: t(46), rtt: nil), down: true, enabled: enabled)
    #expect(!repeated)
    #expect(restored.active.isEmpty)
}

@Test func maintenanceEarlyEndAndSiteIsolation() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    var plan = MaintenanceSchedule()
    let a = MaintenanceWindow(targets: [2], start: t(1), end: t(60), mode: .mute, reason: "A")
    let b = MaintenanceWindow(targets: [2], start: t(3), end: t(30), mode: .pause, reason: "B")
    try plan.add(a)
    try plan.add(b)
    _ = plan.advance(to: t(6), enabled: [2])
    plan.cancel(b.id, at: t(8))
    _ = plan.advance(to: t(8), enabled: [2])
    #expect(plan.active[2] == .mute && !plan.waiting(2))
    plan.cancel(a.id, at: t(9))
    _ = plan.advance(to: t(9), enabled: [2])
    #expect(plan.waiting(2) && plan.mode(2, at: t(8)) == .mute)
    let disabled = plan.reminder(2, sample: .init(t: t(10),rtt: nil), down: true, enabled: [])
    #expect(!disabled)
    let store = SiteFile<MaintenanceSchedule>(base: base, siteID: "A", name: "maintenance")
    try store.save(plan)
    #expect(try store.load() == plan)
    #expect(try SiteFile<MaintenanceSchedule>(base: base, siteID: "B", name: "maintenance").load() == nil)
}

@Test func maintenanceSmartFiltersAndLegacyDetails() throws {
    let old = Data(#"{"alias":"PLC","tags":["Line"],"location":"A-01","assetID":"","notes":"","managementURL":""}"#.utf8)
    var details = try JSONDecoder().decode(DeviceDetails.self, from: old)
    #expect(details.important == nil && details.category == nil)
    details.category = "PLC"
    details.important = true
    var g = SmartGroup()
    g.location = "A"
    g.category = "plc"
    g.tag = "line"
    g.important = true
    g.recentIssue = true
    g.noAsset = true
    g.acceptance = .pending
    #expect(g.matches(details, recent: true, results: [.pending]))
    #expect(!g.matches(details, recent: false, results: [.pending]))
    #expect(!g.matches(details, recent: true, results: [.pass]))
    details.assetID = "M1"
    #expect(!g.matches(details, recent: true, results: [.pending]))
}

@Test func maintenanceGroupedReminderFiresOnce() throws {
    var plan = MaintenanceSchedule()
    try plan.add(.init(targets: [1,2,3], start: t(1), end: t(2), mode: .mute, reason: "A"))
    let enabled: Set<UInt32> = [1,2,3]
    _ = plan.advance(to: t(1), enabled: enabled)
    _ = plan.advance(to: t(2), enabled: enabled)
    var batch = QualityBatch()
    var starts = 0
    for ip in [1,2,3,1,2,3] as [UInt32] {
        let recovered = ip == 2
        if plan.reminder(ip, sample: .init(t: t(3), rtt: recovered ? 1 : nil), down: !recovered, enabled: enabled),
           batch.add(ip, enabled: enabled) { starts += 1 }
    }
    let group = batch.drain(enabled: enabled)
    #expect(starts == 1 && group == [1,3])
}
