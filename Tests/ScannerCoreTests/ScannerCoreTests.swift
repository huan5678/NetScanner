import Foundation
import Network
import Testing
@testable import ScannerCore

@Test func parsesInput() throws {
    #expect(try NetScan.parseRange("192.168.0.90-110").count == 21)
    #expect(try NetScan.parseRange("10.0.0.0/30").map(IPv4.string) == ["10.0.0.1", "10.0.0.2"])
    #expect(try NetScan.parseRange("10.0.0.5, 10.0.0.1-10.0.0.3, 10.0.0.5").count == 4)
    #expect(try NetScan.parseRange("10.0.0.1 10.0.0.2\n10.0.0.3\r\n\t10.0.0.4，10.0.0.5").count == 5)
    #expect(try NetScan.parseRange("10.0.0.1 - 3\n10.0.0.8 / 30").map(IPv4.string)
        == ["10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.9", "10.0.0.10"])
    #expect(throws: (any Error).self) { try NetScan.parseRange(" \n ") }
    #expect(throws: (any Error).self) { try NetScan.parseRange("10.0.0.9-3") }
    #expect(throws: (any Error).self) { try NetScan.parseRange("10.0.0.0/8") }
    #expect(throws: (any Error).self) { try NetScan.parseRange("10.0.0.256") }
    #expect(try NetScan.parsePorts("22, 80-82") == [22, 80, 81, 82])
    #expect(try NetScan.parsePorts("") == NetScan.defaultPorts)
    #expect(throws: (any Error).self) { try NetScan.parsePorts("0-5") }
}

@Test func parsesMACAndVendor() {
    let arp = """
    ? (192.168.0.1) at 0:1b:78:1d:64:6f on en0 ifscope [ethernet]
    ? (192.168.0.9) at (incomplete) on en0 ifscope [ethernet]
    """
    #expect(NetScan.parseARP(arp) == [IPv4.parse("192.168.0.1")!: "00:1B:78:1D:64:6F"])
    let db = VendorDB(text: "00-1B-78   (hex)\t\tHewlett Packard\r\n001B78     (base 16)\t\tHewlett Packard\r\n")
    #expect(db.lookup("00:1B:78:1D:64:6F") == "Hewlett Packard")
    #expect(db.lookup("02:00:00:00:00:01")?.contains("隨機") == true)
}

@Test func parsesLsof() {
    let text = """
    p948
    cControlCenter
    f9
    tIPv4
    PTCP
    n*:7000
    TST=LISTEN
    TQR=0
    f30
    tIPv6
    PUDP
    n*:5353
    p976
    cGoogle Chrome Helper
    f18
    tIPv4
    PTCP
    n192.168.0.2:52344->17.1.2.3:443
    TST=ESTABLISHED
    """
    let s = NetScan.parseLsof(text)
    #expect(s.count == 3)
    #expect(s[0].command == "ControlCenter" && s[0].localPort == 7000 && s[0].isListening)
    #expect(s[1].proto == "UDP" && s[1].family == "IPv6" && s[1].isListening && s[1].state == nil)
    #expect(s[2].pid == 976 && s[2].command == "Google Chrome Helper")
    #expect(s[2].local == "192.168.0.2:52344" && s[2].remote == "17.1.2.3:443" && !s[2].isListening)
}

@Test func favoritesRoundTrip() throws {
    var h = ScanHost(ipValue: IPv4.parse("192.168.0.110")!, name: "PATRICK")
    h.ports = [OpenPort(port: 443, service: "HTTPS", banner: nil)]
    let back = try JSONDecoder().decode([ScanHost].self, from: JSONEncoder().encode([h]))
    #expect(back == [h])

    // 沒有 MAC 用 IP 當 key；有 MAC 後改用 MAC，換 IP 時 key 不變
    #expect(h.favoriteKey == "ip:192.168.0.110")
    h.mac = "00:1F:D0:2E:3C:C9"
    let moved = ScanHost(ipValue: IPv4.parse("192.168.0.57")!, mac: "00:1F:D0:2E:3C:C9")
    #expect(h.favoriteKey == "00:1F:D0:2E:3C:C9" && moved.favoriteKey == h.favoriteKey)
}

@Test func unboundUDPIsNotListening() {
    let s = NetScan.parseLsof("p1\ncfoo\nf3\ntIPv4\nPUDP\nn*:*\n")
    #expect(s.count == 1 && !s[0].isListening)
}

@Test func listsRealLocalSockets() async {
    // 本機一定至少有東西在監聽或連線（真實執行 lsof）
    #expect(await !NetScan.localSockets().isEmpty)
}

@Test func probesLocalhost() async throws {
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { c in
        c.start(queue: .global())
        c.send(content: Data("SSH-2.0-Test\r\n".utf8), completion: .idempotent)
    }
    let ready = AsyncStream<Void> { s in
        listener.stateUpdateHandler = { if case .ready = $0 { s.yield(); s.finish() } }
    }
    listener.start(queue: .global())
    for await _ in ready { break }
    let port = try #require(listener.port?.rawValue)

    #expect(await NetScan.probe("127.0.0.1", port, timeout: 2, grabBanner: true) == .open("SSH-2.0-Test"))
    listener.cancel()
    try await Task.sleep(for: .milliseconds(200))
    #expect(await NetScan.probe("127.0.0.1", port, timeout: 2) == .refused)
    #expect(await NetScan.pingSweep([IPv4.parse("127.0.0.1")!], wait: 0.5) == [IPv4.parse("127.0.0.1")!])
}
