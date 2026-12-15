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

/// 每種語言的翻譯要有相同的 key，避免某語言漏翻
@Test func translationsHaveSameKeys() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources")
    func keys(_ lang: String) throws -> Set<String> {
        let url = root.appendingPathComponent("\(lang).lproj/Localizable.strings")
        return Set((try #require(NSDictionary(contentsOf: url) as? [String: String])).keys)
    }
    let en = try keys("en")
    #expect(!en.isEmpty)
    for lang in ["en", "zh-Hans", "ja", "ko"] {
        let other = try keys(lang)
        #expect(en.symmetricDifference(other).isEmpty, "\(lang) 缺翻譯：\(en.symmetricDifference(other))")
        // 檔案裡寫的每一條都要真的被讀進去：條目擠到註解或同一行裡時，四個檔案會一起少，上面的比對抓不到
        let text = try String(contentsOf: root.appendingPathComponent("\(lang).lproj/Localizable.strings"), encoding: .utf8)
        let written = text.split(separator: "\n").filter { $0.hasPrefix("\"") && $0.contains("\" = \"") }.count
        #expect(other.count == written, "\(lang)：檔案寫了 \(written) 條，實際讀到 \(other.count) 條")
        #expect(!text.contains("*/\\n"), "\(lang)：有字面的 \\n，換行沒寫對")
    }
    // 最近加的提示文字要有翻譯
    #expect(en.contains("這個網段經過路由器或 VPN，拿不到 MAC 和製造商"))
}

@Test func terminatesOnlyThatProcess() throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sleep")
    p.arguments = ["30"]
    try p.run()
    try NetScan.terminate(pid: p.processIdentifier, force: false)
    p.waitUntilExit()
    #expect(p.terminationReason == .uncaughtSignal && p.terminationStatus == SIGTERM)
    #expect(throws: KillError.notFound) { try NetScan.terminate(pid: p.processIdentifier, force: true) }
    #expect(throws: KillError.protected) { try NetScan.terminate(pid: getpid(), force: false) }
    #expect(throws: KillError.protected) { try NetScan.terminate(pid: 1, force: false) }
}

@Test func buildsUDPProbePackets() {
    // DNS：12 byte header（1 個問題）+ 根網域 + type NS + class IN
    #expect(NetScan.dnsQuery(name: [], type: 2) == [0x4E, 0x53, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1])
    let mdns = NetScan.dnsQuery(name: ["_services", "_dns-sd", "_udp", "local"], type: 12)
    #expect(Array(mdns[12...]) == [9] + Array("_services".utf8) + [7] + Array("_dns-sd".utf8) + [4] + Array("_udp".utf8)
        + [5] + Array("local".utf8) + [0, 0, 12, 0, 1])
    // SNMP：外層 SEQUENCE 長度要等於剩下的位元組數
    let snmp = NetScan.snmpGetSysDescr
    #expect(snmp.count == 43 && Int(snmp[1]) == snmp.count - 2)
    // NetBIOS：名稱 "*" 編碼成 "CK" + 15 組 "AA"
    let nb = NetScan.netbiosStatusQuery
    #expect(nb.count == 50 && String(decoding: nb[13..<45], as: UTF8.self) == "CK" + String(repeating: "AA", count: 15))
    #expect(Array(nb[46...]) == [0x00, 0x21, 0x00, 0x01])
}

@Test func parsesUDPReplies() {
    // SNMP 回應：最後一個 OCTET STRING 是 sysDescr（短格式與 0x81 長格式）
    let desc = Array("HP ETHERNET MULTI-ENVIRONMENT".utf8)
    #expect(NetScan.snmpString([0x30, 0x10, 0x04, 0x06] + Array("public".utf8) + [0x04, UInt8(desc.count)] + desc)
        == "HP ETHERNET MULTI-ENVIRONMENT")
    let long = [UInt8](repeating: UInt8(ascii: "x"), count: 130)
    #expect(NetScan.snmpString([0x30, 0x00, 0x04, 0x81, 130] + long)?.count == 80)
    #expect(NetScan.snmpString([0x30, 0x03, 0x02, 0x01, 0x00]) == nil)
    // NetBIOS NBSTAT 回應：第 57 byte 起是第一個名稱（15 字元，空白補齊）
    var nb = [UInt8](repeating: 0, count: 90)
    nb[56] = 1
    nb.replaceSubrange(57..<72, with: Array("PATRICK        ".utf8))
    #expect(NetScan.netbiosName(nb) == "PATRICK")
    #expect(NetScan.netbiosName([UInt8](repeating: 0, count: 40)) == nil)
}

@Test func oldFavoritesDecodeAsTCP() throws {
    let json = #"[{"ipValue":3232235630,"ports":[{"port":443,"service":"HTTPS"}]}]"#
    let hosts = try JSONDecoder().decode([ScanHost].self, from: Data(json.utf8))
    #expect(hosts[0].ports[0].transport == .tcp && hosts[0].ports[0].id == "tcp/443")
}

@Test func exchangesUDPOnLocalhost() throws {
    // 本機 UDP 回應器：收到什麼就回 "pong"
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    try withUnsafeMutablePointer(to: &addr) { p in
        try p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            try #require(bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0)
        }
    }
    let port = UInt16(bigEndian: addr.sin_port)
    Thread.detachNewThread {
        var buf = [UInt8](repeating: 0, count: 64), from = sockaddr(), fl = socklen_t(MemoryLayout<sockaddr>.size)
        if recvfrom(fd, &buf, buf.count, 0, &from, &fl) > 0 { _ = sendto(fd, "pong", 4, 0, &from, fl) }
    }
    let lo = IPv4.parse("127.0.0.1")!
    #expect(NetScan.udpExchange(lo, port, [1, 2, 3], timeout: 2) == .reply(Array("pong".utf8)))
    // 沒人監聽的 UDP port：系統回 ICMP port unreachable → refused
    #expect(NetScan.udpExchange(lo, 9, [1], timeout: 2) == .refused)
}

/// 實際對網路探測（預設略過）：NETSCAN_LIVE=1 swift test --filter liveUDP
@Test(.enabled(if: ProcessInfo.processInfo.environment["NETSCAN_LIVE"] != nil))
func liveUDP() async throws {
    // 本機的 mDNSResponder 會回應 unicast mDNS 查詢
    let mdns = await NetScan.probeUDP(IPv4.parse("127.0.0.1")!, 5353, timeout: 2)
    print("mDNS 127.0.0.1:", mdns)
    if let gw = ProcessInfo.processInfo.environment["NETSCAN_GATEWAY"], let ip = IPv4.parse(gw) {
        for port in NetScan.udpPorts { print("\(gw) udp/\(port):", await NetScan.probeUDP(ip, port, timeout: 2)) }
    }
    if case .open = mdns {} else { Issue.record("mDNS 沒回應：\(mdns)") }

    // 完整掃描流程：UDP 結果要出現在主機的 port 清單裡
    var host: ScanHost?
    for await e in NetScan.scan(ips: [IPv4.parse("127.0.0.1")!], ports: [1]) {
        if case .host(let h) = e { host = h }
    }
    print("scan 127.0.0.1 ports:", host?.ports.map(\.id) ?? [])
    #expect(host?.ports.contains { $0.transport == .udp && $0.port == 5353 && $0.service == "mDNS" } == true)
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
    var list = DiagnosticList()
    list.name = "Loopback"
    list.target = "127.0.0.1"
    list.port = String(port)
    let observed = await DiagnosticProbe.run(.service, list, .init())
    #expect(observed.service == .passed)
    #expect(observed.source == "127.0.0.1")
    listener.cancel()
    try await Task.sleep(for: .milliseconds(200))
    let refused = await DiagnosticProbe.run(.service, list, .init())
    #expect(refused.service == .failed)
    #expect(await NetScan.probe("127.0.0.1", port, timeout: 2) == .refused)
    #expect(await NetScan.pingSweep([IPv4.parse("127.0.0.1")!], wait: 0.5) == [IPv4.parse("127.0.0.1")!])
}

@Test func cidrWithHostBitsIsFlagged() {
    #expect(NetScan.cidrFixes("192.168.1.0/24, 10.0.0.0/16") == [])
    #expect(NetScan.cidrFixes("192.168.1.5/24") == [.init(given: "192.168.1.5/24", network: "192.168.1.0/24",
                                                          first: "192.168.1.1", last: "192.168.1.254")])
    #expect(NetScan.cidrFixes("10.1.2.3 / 16 192.168.0.9") .map(\.network) == ["10.1.0.0/16"])
    #expect(NetScan.cidrFixes("192.168.1.7/32") == [])   // /32 就是單一主機
}

/// 手動組一筆路由表項目（rt_msghdr + sockaddr_in + sockaddr_dl），確認 sysctl 版 ARP 解析讀得出 IP 與 MAC
@Test func arpRouteDumpParses() {
    func bytes<T>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v) { Array($0) } }
    var sin = sockaddr_in()
    sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    sin.sin_family = sa_family_t(AF_INET)
    sin.sin_addr.s_addr = UInt32(0xC0A8_0101).bigEndian   // 192.168.1.1
    var sdl = sockaddr_dl()
    sdl.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
    sdl.sdl_family = sa_family_t(AF_LINK)
    sdl.sdl_nlen = 3
    sdl.sdl_alen = 6
    withUnsafeMutableBytes(of: &sdl.sdl_data) { d in
        for (i, b) in (Array("en0".utf8) + [0x30, 0x4F, 0x75, 0xFB, 0x2B, 0x28]).enumerated() { d[i] = b }
    }
    var hdr = rt_msghdr()
    let body = bytes(sin) + bytes(sdl)
    hdr.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + body.count)
    let one = bytes(hdr) + body
    // 第二筆：MAC 全是 0（還沒解析完成），要略過
    var empty = sdl
    withUnsafeMutableBytes(of: &empty.sdl_data) { d in for i in 3..<9 { d[i] = 0 } }
    var sin2 = sin
    sin2.sin_addr.s_addr = UInt32(0xC0A8_0102).bigEndian
    let body2 = bytes(sin2) + bytes(empty)
    let two = bytes(hdr) + body2
    #expect(NetScan.parseRouteDump(one + two) == [0xC0A8_0101: "30:4F:75:FB:2B:28"])
}

@Test func offLinkTargetsAreDetected() throws {
    let lan: [(net: UInt32, mask: UInt32)] = [(0xC0A8_0100, 0xFFFF_FF00)]   // 192.168.1.0/24
    #expect(!NetScan.hasOffLinkTargets(try NetScan.parseRange("192.168.1.0/24"), networks: lan))
    #expect(NetScan.hasOffLinkTargets(try NetScan.parseRange("192.168.59.0/24"), networks: lan))   // 經 VPN
    #expect(NetScan.hasOffLinkTargets(try NetScan.parseRange("192.168.1.10, 10.0.0.1"), networks: lan))
    #expect(NetScan.hasOffLinkTargets([0xC0A8_0105], networks: []))   // 沒有任何區網介面
    #expect(!NetScan.hasOffLinkTargets([0x7F00_0001], networks: lan))  // 127.0.0.1 是本機，不算經過路由器
}
