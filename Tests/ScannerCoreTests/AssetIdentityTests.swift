import Foundation
import Testing
@testable import ScannerCore

private func host(_ ip: String, _ mac: String?, _ name: String = "Motor") -> SnapshotHost {
    var h = ScanHost(ipValue: IPv4.parse(ip)!)
    h.mac = mac
    h.name = name
    return SnapshotHost(h)
}

private func snapshot(_ hosts: [SnapshotHost], limited: Bool = false, site: String = "A") -> ScanSnapshot {
    ScanSnapshot(siteID: site, targets: (1...12).map { IPv4.parse("192.0.2.\($0)")! }, ports: [],
                 observed: hosts, cancelled: limited)
}

@Test func assetIdentityConservativeAndRepeatable() throws {
    var ledger = AssetLedger(siteID: "A")
    let a = snapshot([host("192.0.2.1","00:11:22:33:44:01"),host("192.0.2.2","02:11:22:33:44:01"),host("192.0.2.3",nil)])
    let b = snapshot([host("192.0.2.5","00:11:22:33:44:01"),host("192.0.2.2","02:11:22:33:44:02"),host("192.0.2.3",nil),
                      host("192.0.2.1","00:11:22:33:44:05")])
    try ledger.observe(a)
    try ledger.observe(b)
    let saved = ledger
    try ledger.observe(a)
    try ledger.observe(b)
    #expect(ledger == saved && ledger.links.count == 7)
    #expect(ledger.assets.count == 6 && ledger.assets.filter(\.candidate).count == 4)
    let moved = try #require(ledger.assets.first { $0.links.count == 2 })
    #expect(Set(moved.addresses.map(\.literal)) == ["192.0.2.1","192.0.2.5"])
    #expect(throws: SnapshotError.self) { try ledger.observe(snapshot(a.hosts, site: "B")) }
    #expect(ledger == saved)
}

@Test func assetManualMergeSplitAndUndo() throws {
    var ledger = AssetLedger(siteID: "A")
    try ledger.observe(snapshot([host("192.0.2.1","00:11:22:33:44:01"),host("192.0.2.2","00:11:22:33:44:02")]))
    let before = ledger
    let first = ledger.links[0]
    let second = ledger.links[1]
    try ledger.move([second.id], to: first.owner)
    #expect(ledger.assets.count == 1 && ledger.assets[0].links.count == 2)
    try ledger.move([second.id], to: nil)
    #expect(ledger.assets.count == 2)
    ledger.undo()
    #expect(ledger.assets.count == 1)
    ledger.undo()
    #expect(ledger == before)
    let v6 = AssetEvidence(source: .manual, sourceID: "v6", address: DeviceAddress("fe80::1%en0")!,
                           adapter: "en0", observed: Date(), assetNumber: "A-01")
    try ledger.associate(v6, with: first.owner)
    #expect(ledger.assets.first { $0.id == first.owner }?.addresses.count == 2)
    let data = try JSONEncoder().encode(ledger)
    #expect(try JSONDecoder().decode(AssetLedger.self, from: data) == ledger)
    #expect(!String(decoding: data, as: UTF8.self).contains("credential"))
}

@Test func assetDesignDiffAndPreview() throws {
    var ledger = AssetLedger(siteID: "A")
    let site = Site(id: "A", name: "Plant")
    let actual = snapshot([host("192.0.2.1","00:11:22:33:44:01"),host("192.0.2.2","00:11:22:33:44:02"),
                           host("192.0.2.3",nil),host("192.0.2.4","00:11:22:33:44:04")])
    try ledger.observe(actual)
    let csv = """
    site,asset,ip,mac
    A,X,192.0.2.1,00:11:22:33:44:01
    A,Y,192.0.2.5,00:11:22:33:44:02
    A,Z,192.0.2.3,
    A,M,192.0.2.6,00:11:22:33:44:06
    """
    let plan = try ExpectedAsset.parse(csv, site: site)
    let rows = ledger.differences(plan, snapshot: actual)
    #expect(rows.map(\.status) == [.matched,.changed,.uncertain,.notSeen,.unregistered])
    #expect(ledger.expected.isEmpty)
    #expect(ledger.differences([plan[3]], snapshot: snapshot([],limited: true)).first?.status == .uncertain)
    #expect(throws: Error.self) { try ExpectedAsset.parse(csv, site: Site(id: "B",name: "other")) }
}

@MainActor @Test func assetLegacyRecordsStayAtTheirOriginalKeys() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: key))
    defer { prefs.removePersistentDomain(forName: key); try? FileManager.default.removeItem(at: dir) }
    let site = Site(id: "A", name: "A")
    let devices = DeviceDirectory(defaults: prefs, siteID: site.id)
    var h = ScanHost(ipValue: 1)
    h.mac = "00:11:22:33:44:01"
    var details = DeviceDetails()
    details.notes = "Keep me"
    try devices.save(details, for: h)
    let saved = site.credentialAccount(for: h.favoriteKey, observed: h)
    let book = AssetBook(site: site, base: dir)
    let snap = snapshot([SnapshotHost(h),host("192.0.2.4", "00:11:22:33:44:02")])
    book.change { try $0.observe(snap) }
    let original = book.ledger.links[0].owner
    book.change { try $0.move([$0.links[1].id], to: original) }
    #expect(AssetBook(site: site, base: dir).ledger.assets.count == 1)
    #expect(AssetBook(site: Site(id: "B", name: "B"), base: dir).ledger.links.isEmpty)
    #expect(devices[h].notes == "Keep me")
    #expect(site.credentialAccount(for: h.favoriteKey, observed: h) == saved)
}
