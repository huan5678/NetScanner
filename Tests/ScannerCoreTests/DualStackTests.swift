import Foundation
import Testing
@testable import ScannerCore

private let site = Site(id: "dual", name: "Lab")
private let v4 = DeviceAddress("192.0.2.5")!
private let v6 = DeviceAddress("2001:db8:1234:abcd::42")!

@Test func dualCanonicalAddressesAndScope() throws {
    #expect(DeviceAddress("2001:0DB8:1234:ABCD:0000:0000:0000:0042") == v6)
    #expect(DeviceAddress("fe80::1%en0") != DeviceAddress("fe80::1%en5"))
    #expect(DeviceAddress("fe80::1") == nil)
    #expect(DeviceAddress("fe80::1%") == nil)
    #expect(DeviceAddress("fe90::9") == nil)
    #expect(DeviceAddress("fe80::1%en0%en1") == nil)
    #expect(DeviceAddress("::1%a/b") == nil)
    #expect(DeviceAddress("2001:db8::/64") == nil)
    #expect(DeviceAddress("ff02::1%en0")?.singleTarget == false)
    #expect(DeviceAddress("::")?.singleTarget == false)
    #expect(DeviceAddress("::ffff:192.0.2.1")?.singleTarget == false)
    #expect(DeviceAddress("::1")?.singleTarget == true)
    let link = try #require(DeviceAddress("febf::c%en8"))
    #expect(try JSONDecoder().decode(DeviceAddress.self, from: JSONEncoder().encode(link)) == link)
}

@Test func dualRouteValidationAndLoopback() async throws {
    let target = try #require(DeviceAddress("fe80::1%en0"))
    #expect(TargetDiagnostic.path("interface: en5\nflags: <UP>", for: target) == nil)
    #expect(TargetDiagnostic.path("interface: en0\nflags: <UP,REJECT>", for: target) == nil)
    #expect(TargetDiagnostic.path("", for: target) == nil)
    let valid = try #require(TargetDiagnostic.path("interface: en0\ngateway: fe80::2%en0\nflags: <UP,GATEWAY>",for:target))
    #expect(valid.gateway == "fe80::2%en0")
    let bogus = AddressReading(siteID: "A", asset: UUID(), address: target, time: Date(), route: "en5", latency: 3, status: .reply)
    #expect(bogus.status == .unavailable && bogus.latency == nil)
    let missing = await TargetDiagnostic.measure(DeviceAddress("fe80::1%noSuchQADevice")!, siteID: "A", asset: UUID())
    #expect(missing.status == .invalidInterface)
    let loopback = await TargetDiagnostic.measure(DeviceAddress("::1")!, siteID: "A", asset: UUID())
    #expect(loopback.route == "lo0" && loopback.status == .reply && loopback.latency != nil)
}

@Test func dualRotationRetainsAssetAndSnapshotHistory() throws {
    var ledger = AssetLedger(siteID: site.id)
    let owner = try ledger.addManual(name:"A",address:v4)
    let first = AssetEvidence(source:.manual,sourceID:"first",address:v6,observed:Date())
    try ledger.associate(first,with:owner)
    var a = ScanSnapshot(siteID:site.id,targets:[],ports:[],observed:[])
    let oldData = try JSONEncoder().encode(a)
    a.addressLinks = ledger.assets.compactMap(\.addressSnapshot)
    let next = AssetEvidence(source:.manual,sourceID:"next",address:DeviceAddress("2001:db8::43")!,observed:Date())
    try ledger.associate(next,with:owner,replacing:first.id)
    var b = ScanSnapshot(siteID:site.id,targets:[],ports:[],observed:[])
    b.addressLinks = ledger.assets.compactMap(\.addressSnapshot)
    let changes = try #require(AddressSnapshot.compare(a,b))
    #expect(changes.count == 1 && changes[0].id == owner)
    #expect(changes[0].after?.addresses == Set([v4,next.address]))
    #expect(ledger.assets.count == 1 && ledger.assets[0].links.count == 3)
    #expect(AddressSnapshot.compare(try JSONDecoder().decode(ScanSnapshot.self,from:oldData), b) == nil)
    #expect(try a.differences(to:b).isEmpty)
    ledger.undo()
    #expect(ledger.assets[0].addressSnapshot?.addresses == Set([v4,v6]))
    #expect(ledger.links.count == 2)
}

@Test func dualReportRedactsScopedAddressesWithoutDamagingTimes() throws {
    let id = UUID()
    let target = DeviceAddress("fe80::ab%en8")!
    let reading = AddressReading(siteID:site.id, asset:id, address:target,time:Date(),
                                 route:"en8",gateway:"fe80::1%en8",latency:3.5,status:.reply)
    let noRoute = AddressReading(siteID:site.id,asset:id,address:v6,time:Date(),status:.noRoute)
    let foreign = AddressReading(siteID:"B",asset:id,address:v4,time:Date(),status:.timeout)
    let input = ReportInput(site:site,snapshots:[],evidence:[],history:.init(),addresses:[reading,noRoute,foreign])
    var draft = input.initial()
    draft.sections = []
    draft.includeAddressDiagnostics = true
    draft.note = "14:15:16 [fe80::ab%en8] http://[2001:0DB8:1234:ABCD:0000:0000:0000:0042]:80 ::ffff:192.0.2.5"
    let report = AcceptanceReport(input,draft)
    #expect(report.note.contains("14:15:16") && report.overall == .missing)
    #expect(report.checks.count == 2 && report.count(.pass) == 1)
    let csv = SiteCSV.encode(AddressReading.csv(input.addresses,mask:true))
    let text = report.note + report.checks.map(\.source).joined() + report.tables.flatMap(\.rows).flatMap { $0 }.joined() + csv
    for secret in ["fe80","en8","0DB8","2001:","192.0.2.5"] { #expect(!text.contains(secret)) }
    draft.masks.remove(.ip)
    #expect(AcceptanceReport(input,draft).checks.contains { $0.source.contains("fe80::ab%en8") })
    let stats = AddressStats([reading,noRoute,foreign])
    #expect(stats.missing == 1 && stats.loss == 50 && stats.mean == 3.5)
}

@MainActor @Test func dualHistoryIsolationStopAndPolicy() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:key))
    defer { try? FileManager.default.removeItem(at:dir); defaults.removePersistentDomain(forName:key) }
    let catalog = SiteCatalog(defaults: defaults)
    let id = UUID(), siteID = catalog.currentID
    let log = AddressHistory(siteID:siteID,base:dir)
    log.append(.init(siteID:siteID,asset:id,address:v6,time:Date(),status:.timeout))
    log.append(.init(siteID:"B",asset:id,address:v6,time:Date(),status:.timeout))
    #expect(AddressHistory(siteID:siteID,base:dir).readings.count == 1)
    #expect(AddressHistory(siteID:"B",base:dir).readings.isEmpty)
    catalog.policy.set(.offline)
    log.start(v6,asset:id,policy:catalog.policy,repeatChecks:true) { addr, s, id in
        Issue.record("offline request")
        return .init(siteID:s,asset:id,address:addr,time:Date(),status:.timeout)
    }
    #expect(!log.running)
    catalog.policy.set(.readOnly)
    log.start(v6,asset:id,policy:catalog.policy,repeatChecks:true) { addr,s,id in
        try? await Task.sleep(for:.milliseconds(100))
        return .init(siteID:s,asset:id,address:addr,time:Date(),status:.timeout)
    }
    try await Task.sleep(for:.milliseconds(15))
    log.stop()
    try await Task.sleep(for:.milliseconds(120))
    #expect(!log.running && log.readings.count == 1)
}

@Test func dualMasksWorkIndependentlyOfMACs() {
    let input = ReportInput(site:site,snapshots:[],evidence:[],history:.init())
    let ipv6 = "2001:db8:1234:abcd:1234:5678:90ab:cdef"
    let scoped = "fe80::21%en8"
    let mac = "00:11:22:33:44:55"
    var draft = input.initial()
    draft.note = "\(ipv6) · \(scoped) · \(mac) · AA-BB-CC-DD-EE-FF"
    draft.masks = [.mac]
    let privateNote = AcceptanceReport(input,draft).note
    #expect(privateNote.contains(ipv6) && privateNote.contains(scoped))
    #expect(!privateNote.contains(mac) && !privateNote.contains("AA-BB-CC"))
    draft.masks = [.ip]
    let masked = AcceptanceReport(input,draft).note
    #expect(masked.contains(mac) && !masked.contains(ipv6) && !masked.contains("en8"))
    #expect(DeviceAddress.maskIPv6("::1 / [fe80::1%en0] / 14:00:10") == "••• / [•••] / 14:00:10")
}
