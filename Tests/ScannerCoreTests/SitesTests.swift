import Foundation
import Testing
@testable import ScannerCore

@MainActor @Test func sitesPreserveLegacyDataAndRename() throws {
    let suite = "sites.\(UUID())"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    d.set("192.168.1.0/24", forKey: "scanRange")
    d.set(["original"], forKey: "knownDevices")
    let catalog = SiteCatalog(defaults: d)
    let a = catalog.current
    #expect(a.id == "default")
    var b = Site(name: "二廠")
    try catalog.save(b)
    #expect(catalog.currentID == a.id)
    for key in ["scanRange", "scanPorts", "favorites", "knownDevices"] {
        #expect(a.key(key) == key)
        #expect(d.object(forKey: b.key(key)) == nil)
        d.set("B", forKey: b.key(key))
    }
    var host = ScanHost(ipValue: 0xC0A80115)
    host.mac = "00:11:22:33:44:55"
    for site in [a, b] {
        var record = DeviceDetails()
        record.alias = site.name
        try DeviceDirectory(defaults: d, siteID: site.id).save(record, for: host)
        ModbusLabels.save([1: ModbusLabel(name: site.name)], host: site.key(host.favoriteKey), unit: 1, table: .holdingRegisters, defaults: d)
    }
    catalog.activate(b.id)
    b.name = "二廠改名"
    try catalog.save(b)
    let reload = SiteCatalog(defaults: d)
    #expect(reload.current == b)
    #expect(reload.sites.count == 2)
    #expect(d.string(forKey: b.key("scanRange")) == "B")
    #expect(d.stringArray(forKey: a.key("knownDevices")) == ["original"])
    #expect(DeviceDirectory(defaults: d, siteID: b.id)[host].alias == "二廠")
    #expect(DeviceDirectory(defaults: d, siteID: a.id)[host].alias == a.name)
    #expect(ModbusLabels.load(host: b.key(host.favoriteKey), unit: 1, table: .holdingRegisters, defaults: d)[1]?.name == "二廠")
    #expect(ModbusLabels.load(host: a.key(host.favoriteKey), unit: 1, table: .holdingRegisters, defaults: d)[1]?.name == a.name)
    #expect(throws: SiteCatalog.SiteError.self) { try reload.save(Site(name: " 二廠改名 ")) }
    #expect(throws: SiteCatalog.SiteError.self) { try reload.save(Site(name: "  ")) }
    reload.activate("missing")
    #expect(reload.current == b)
    reload.activate(a.id)
    #expect(SiteCatalog(defaults: d).current.id == a.id)
}

@Test func sitesRejectUnverifiedCredentials() throws {
    let a = Site(id: "default", name: "A"), b = Site(name: "B")
    var device = ScanHost(ipValue: 0xC0A80115)
    let ipKey = device.favoriteKey
    #expect(a.credentialAccount(for: ipKey, observed: device) == nil)
    device.mac = "02:44:6A:7B:01:21"
    let key = device.favoriteKey
    let account = try #require(a.credentialAccount(for: key, observed: device))
    #expect(account == key)
    var fakeStore = [account: "A"]
    let other = try #require(b.credentialAccount(for: key, observed: device))
    #expect(fakeStore[other] == nil)
    fakeStore[other] = "B"
    #expect(fakeStore[account] == "A")
    #expect(a.credentialAccount(for: key, observed: nil) == nil)
    #expect(a.credentialAccount(for: ipKey, observed: device) == nil)
    device.mac = "02:44:6A:7B:02:21"
    #expect(a.credentialAccount(for: key, observed: device) == nil)
    device.mac = nil
    #expect(a.credentialAccount(for: key, observed: device) == nil)
}

@MainActor @Test func siteMatchesAreSuggestionsOnly() throws {
    let suite = "sites.\(UUID())"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    let catalog = SiteCatalog(defaults: d)
    let profiles = ["A", "B"].map {
        RouteProfile(name: $0, order: [], configs: [:], routes: [:], trigger: RouteTrigger(service: "USB", subnet: "192.168.1.0/24"))
    }
    for p in profiles { try catalog.save(Site(name: p.name, profile: p.name)) }
    let net = NetworkState(service: "USB", device: "en7", gateway: "192.168.1.1")
    #expect(catalog.candidates(network: net, profiles: profiles).map(\.name) == ["A", "B"])
    #expect(catalog.candidates(network: net, profiles: profiles.reversed()).map(\.name) == ["A", "B"])
    #expect(catalog.currentID == "default")
    catalog.unlink("A")
    #expect(catalog.candidates(network: net, profiles: profiles).map(\.name) == ["B"])
    #expect(catalog.candidates(network: nil, profiles: profiles).isEmpty)
}
