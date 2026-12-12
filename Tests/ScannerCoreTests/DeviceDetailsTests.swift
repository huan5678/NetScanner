import Foundation
import Testing
@testable import ScannerCore

@MainActor @Test func deviceRecordsSurviveReloadAndTrackMACWithinSite() throws {
    let suite = "NetScanner.device-test.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = DeviceDirectory(defaults: defaults)
    var host = ScanHost(ipValue: 1)
    host.mac = "aa:bb:cc:00:00:01"
    host.name = "plc.local"
    #expect(directory[host] == DeviceDetails())
    var edit = directory[host]
    edit.alias = "  一號產線 PLC "
    edit.location = " A 棟 2F "
    edit.assetID = " PLC-A-001 "
    edit.addTags("產線一, 重要設備，產線一、  \n樓上 電表")
    edit.notes = "第一行\n第二行"
    edit.managementURL = " https://plc.local:9443/ui "
    #expect(directory[host].name(for: host) == "plc.local")
    try directory.save(edit, for: host)

    let reloaded = DeviceDirectory(defaults: defaults)
    var moved = ScanHost(ipValue: 2)
    moved.mac = host.mac?.uppercased()
    let record = reloaded[moved]
    #expect(record.name(for: moved) == "一號產線 PLC")
    #expect(record.location == "A 棟 2F")
    #expect(record.assetID == "PLC-A-001")
    #expect(record.tags == ["產線一", "重要設備", "樓上 電表"])
    #expect(record.notes == "第一行\n第二行")
    #expect(record.webURL?.absoluteString == "https://plc.local:9443/ui")
    #expect(DeviceDirectory(defaults: defaults, siteID: "second")[host] == DeviceDetails())

    var replacement = host
    replacement.mac = "AA:BB:CC:00:00:02"
    #expect(reloaded[replacement] == DeviceDetails())
    let manual = ScanHost(ipValue: host.ipValue)
    #expect(reloaded[manual] == DeviceDetails())
    var manualNote = DeviceDetails()
    manualNote.alias = "只知道 IP"
    try reloaded.save(manualNote, for: manual)
    #expect(reloaded[manual] == manualNote)
    #expect(reloaded[replacement] == DeviceDetails())
    #expect(reloaded[host] == record)

    var draft = record
    draft.alias = "   "
    #expect(reloaded[host] == record) // 取消未儲存的修改
    try reloaded.save(draft, for: host)
    #expect(reloaded[host].name(for: host) == "plc.local")
    #expect(reloaded[host].tags == record.tags)
    draft.managementURL = "file:///tmp/no"
    #expect(throws: URLError.self) { try reloaded.save(draft, for: host) }
    #expect(reloaded[host].managementURL == record.managementURL)
    try reloaded.save(DeviceDetails(), for: host)
    #expect(DeviceDirectory(defaults: defaults)[host] == DeviceDetails())
    #expect(DeviceDirectory(defaults: defaults)[manual] == manualNote)
}

@Test func deviceManagementURLRequiresWebHost() {
    var details = DeviceDetails()
    #expect(!details.hasInvalidURL && details.webURL == nil)
    for raw in ["https://switch.local", "HTTP://192.168.1.21:8080/a?a=1#b", "http://[::1]/", "https://example.org/a%20b"] {
        details.managementURL = raw
        #expect(details.webURL != nil, "\(raw)")
    }
    for raw in ["http:", "https://", "http:///x", "//device", "file:///tmp/a", "javascript:alert(1)",
                "ftp://example.org", "https://bad host", "http://plc.local:65536", "http://plc.local:0",
                "http://host:", "https://host:99999999999999999999", "https://foo%2Fbar", "http://[xyz]",
                "http://.example", "https://a..example", "https://user:pw@device.local", "https://foo%20bar", "https://host\\foo", "http://x\n.org"] {
        details.managementURL = raw
        #expect(details.hasInvalidURL, "\(raw)")
    }
}

@Test func deviceSearchAndCommand() throws {
    var host = ScanHost(ipValue: IPv4.parse("192.168.1.21")!)
    host.name = "plc-line01.local"
    host.vendor = "Acme"
    host.mac = "02:44:6A:7B:01:21"
    host.ports = [OpenPort(port: 443, service: "HTTPS", banner: "demo")]
    var details = DeviceDetails()
    details.alias = "一號產線"
    details.location = "A 棟 2F"
    details.assetID = "AB-100"
    details.tags = ["產線一", "重要設備"]
    for term in ["", "一號", "產線一", "a 棟", "ab-100", "plc-line01", ".21", "acme", "6a:7b"] {
        #expect(details.matches(term, host: host), "\(term)")
    }
    #expect(details.matches("443 https", host: host, includeServices: true))
    #expect(!details.matches("倉庫", host: host))
    let base = "192.168.1.0/24"
    #expect(try Command.parse("note .21", base: base) == .note(host.ip))
    #expect(try Command.parse("NOTE 192.168.1.21", base: base) == .note(host.ip))
    #expect(try Command.parse("note", base: base) == .filter("note"))
    #expect(try Command.parse("note abc", base: base) == .filter("note abc"))
}
