import Foundation
import Testing
@testable import ScannerCore

@Test func berEncodesIntegersLengthsAndOIDs() throws {
    #expect(BER.integer(0) == [0x02, 0x01, 0x00])
    #expect(BER.integer(127) == [0x02, 0x01, 0x7F])
    #expect(BER.integer(128) == [0x02, 0x02, 0x00, 0x80])
    #expect(BER.integer(-1) == [0x02, 0x01, 0xFF])
    #expect(BER.integer(-129) == [0x02, 0x02, 0xFF, 0x7F])
    #expect(BER.unsigned(0xFFFF_FFFF, tag: 0x41) == [0x41, 0x05, 0x00, 0xFF, 0xFF, 0xFF, 0xFF])
    #expect(BER.length(200) == [0x81, 0xC8])
    #expect(BER.length(300) == [0x82, 0x01, 0x2C])
    // sysName.0 與含多位元組子識別碼的 enterprises.2636（Juniper）
    #expect(BER.oid(OID("1.3.6.1.2.1.1.5.0")!) == [0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x05, 0x00])
    #expect(BER.oid(OID("1.3.6.1.4.1.2636")!) == [0x06, 0x07, 0x2B, 0x06, 0x01, 0x04, 0x01, 0x94, 0x4C])
    // 解碼要還原
    for v: SNMPValue in [.integer(-129), .integer(1 << 40), .octets(Array("héllo".utf8)), .oid(OID("1.3.6.1.4.1.2636.3")!),
                         .ipAddress([10, 0, 0, 1]), .counter32(.max), .gauge32(5), .timeTicks(123_456), .counter64(.max), .null] {
        var r = BER.Reader(BER.value(v))
        let t = try r.read()
        #expect(try BER.decodeValue(tag: t.tag, t.content) == v)
    }
    #expect(OID("abc") == nil && OID("1") == nil && OID(".1.3.6")?.description == "1.3.6")
    #expect(OID("1.3.6.1.2.1")!.isPrefix(of: OID("1.3.6.1.2.1.1.5.0")!) && OID("1.3.6.1.2.1.1")! < OID("1.3.6.1.2.1.2")!)
}

@Test func usmKeyLocalizationMatchesRFC3414() {
    // RFC 3414 附錄 A.3：密碼 "maplesyrup"、engineID 00..02
    let engine: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    let md5 = SNMPClient.localizedKey(password: "maplesyrup", engineID: engine, .md5)
    #expect(md5 == [0x52, 0x6F, 0x5E, 0xED, 0x9F, 0xCC, 0xE2, 0x6F, 0x89, 0x64, 0xC2, 0x93, 0x07, 0x87, 0xD8, 0x2B])
    let sha = SNMPClient.localizedKey(password: "maplesyrup", engineID: engine, .sha1)
    #expect(sha == [0x66, 0x95, 0xFE, 0xBC, 0x92, 0x88, 0xE3, 0x62, 0x82, 0x23,
                    0x5F, 0xC7, 0x15, 0x1F, 0x12, 0x84, 0x97, 0xB3, 0x8F, 0x3F])
}

@Test func namesAndValueDisplay() {
    #expect(SNMPNames.name(for: OID("1.3.6.1.2.1.1.5.0")!) == "sysName.0")
    #expect(SNMPNames.name(for: OID("1.3.6.1.2.1.2.2.1.2.3")!) == "ifDescr.3")
    #expect(SNMPNames.name(for: OID("1.3.6.1.4.1.9.1.1")!) == "enterprises.9.1.1")
    #expect(SNMPNames.name(for: OID("1.2.3")!) == "1.2.3")
    #expect(SNMPValue.timeTicks(9_000_123).display == "1d 01:00:01.23")
    #expect(SNMPValue.octets([0x00, 0x1B, 0x78, 0x1D, 0x64, 0x6F]).display == "00:1B:78:1D:64:6F")
    #expect(SNMPValue.octets(Array("Linux box".utf8)).display == "Linux box")
}

/// 用 macOS 內建的 snmpd 在隨機 port 起一個測試 agent（v1/v2c community 與三個 v3 使用者）
final class TestAgent {
    let port: UInt16 = UInt16.random(in: 20000...40000)
    private let proc = Process()
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("netscan-snmpd-\(UUID().uuidString)")

    init?() {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/snmpd") else { return nil }
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("persist"), withIntermediateDirectories: true)
        let conf = """
        rocommunity public 127.0.0.1
        createUser shaaes SHA "authpass123" AES "privpass123"
        createUser md5des MD5 "authpass123" DES "privpass123"
        createUser shaonly SHA "authpass123"
        rouser shaaes priv
        rouser md5des priv
        rouser shaonly auth
        sysName netscan-test
        sysLocation lab
        """
        let confURL = dir.appendingPathComponent("snmpd.conf")
        try? conf.write(to: confURL, atomically: true, encoding: .utf8)
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/snmpd")
        proc.arguments = ["-f", "-C", "-Lf", "/dev/null", "-c", confURL.path, "udp:127.0.0.1:\(port)"]
        proc.environment = ["SNMP_PERSISTENT_DIR": dir.appendingPathComponent("persist").path]
        guard (try? proc.run()) != nil else { return nil }
        // 等 agent 可以回應
        var c = SNMPCredentials()
        c.port = port
        for _ in 0..<40 {
            if let cl = try? SNMPClient(host: lo, credentials: c, timeout: 0.2, retries: 0),
               (try? cl.get([OID("1.3.6.1.2.1.1.5.0")!])) != nil { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }

    var lo: UInt32 { IPv4.parse("127.0.0.1")! }

    func creds(_ edit: (inout SNMPCredentials) -> Void) -> SNMPCredentials {
        var c = SNMPCredentials()
        c.port = port
        edit(&c)
        return c
    }

    deinit {
        proc.terminate()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(at: dir)
    }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/sbin/snmpd")))
func snmpAgainstRealAgent() throws {
    let agent = try #require(TestAgent(), "snmpd 沒有啟動成功")
    let sysName = OID("1.3.6.1.2.1.1.5.0")!

    // v2c get
    let v2 = try SNMPClient(host: agent.lo, credentials: agent.creds { $0.version = .v2c })
    #expect(try v2.get([sysName]).first?.value == .octets(Array("netscan-test".utf8)))

    // v2c walk system：要包含 sysLocation，且 OID 嚴格遞增、都在子樹內
    var rows: [SNMPVarBind] = []
    try v2.walk(OID("1.3.6.1.2.1.1")!) { rows.append($0); return true }
    #expect(rows.contains { $0.oid == OID("1.3.6.1.2.1.1.6.0")! && $0.value == .octets(Array("lab".utf8)) })
    #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.oid < $1.oid })
    #expect(rows.allSatisfy { OID("1.3.6.1.2.1.1")!.isPrefix(of: $0.oid) })

    // v1 walk（GetNext）結果要跟 v2c 一樣
    let v1 = try SNMPClient(host: agent.lo, credentials: agent.creds { $0.version = .v1 })
    var rows1: [OID] = []
    try v1.walk(OID("1.3.6.1.2.1.1")!) { rows1.append($0.oid); return true }
    #expect(rows1 == rows.map(\.oid))

    // 大量資料走訪（GetBulk 多批次）與上限
    var many = 0
    try v2.walk(OID("1.3.6.1.2.1")!, limit: 300) { _ in many += 1; return true }
    #expect(many == 300)

    // v3：SHA+AES、MD5+DES、只有 SHA 驗證
    for (user, auth, priv) in [("shaaes", SNMPAuthProtocol.sha1, SNMPPrivProtocol?.some(.aes128)),
                               ("md5des", .md5, .des), ("shaonly", .sha1, nil)] {
        let c = agent.creds {
            $0.version = .v3; $0.user = user; $0.auth = auth; $0.authPassword = "authpass123"
            $0.priv = priv; $0.privPassword = "privpass123"
        }
        let v3 = try SNMPClient(host: agent.lo, credentials: c)
        #expect(try v3.get([sysName]).first?.value == .octets(Array("netscan-test".utf8)), "\(user)")
        var n = 0
        try v3.walk(OID("1.3.6.1.2.1.1")!) { _ in n += 1; return true }
        #expect(n == rows.count, "\(user) walk")
    }

    // 錯誤的密碼、不存在的使用者、錯誤的 community
    let wrongPass = try SNMPClient(host: agent.lo, credentials: agent.creds {
        $0.version = .v3; $0.user = "shaonly"; $0.auth = .sha1; $0.authPassword = "wrongpass123"
    })
    #expect(throws: SNMPError.self) { try wrongPass.get([sysName]) }
    let noUser = try SNMPClient(host: agent.lo, credentials: agent.creds {
        $0.version = .v3; $0.user = "nobody"; $0.auth = .sha1; $0.authPassword = "authpass123"
    })
    #expect(throws: SNMPError.badCredentials(String(localized: "SNMPv3 使用者不存在"))) { try noUser.get([sysName]) }
    // 註：macOS 內建的 snmpd 搭配 -C 時不檢查 community（net-snmp 自己的 snmpget 也一樣），
    // 所以 community 改在 snmpMessageLayout 驗證封包內容；這裡測「沒有 agent」時會逾時
    var none = SNMPCredentials()
    none.port = agent.port &+ 1
    let silent = try SNMPClient(host: agent.lo, credentials: none, timeout: 0.3, retries: 1)
    #expect(throws: SNMPError.timeout) { try silent.get([sysName]) }
}

@Test func snmpMessageLayout() throws {
    // v2c GetRequest：SEQUENCE { version 1, community, PDU A0 { id, 0, 0, varbinds { { oid, NULL } } } }
    let pdu = SNMPClient.pdu(tag: 0xA0, id: 0x1234, a: 0, b: 0, [SNMPVarBind(oid: OID("1.3.6.1.2.1.1.5.0")!, value: .null)])
    let msg = BER.sequence([BER.integer(1), BER.octets(Array("secret".utf8)), pdu])
    #expect(msg == [0x30, 0x27, 0x02, 0x01, 0x01, 0x04, 0x06] + Array("secret".utf8) + [
        0xA0, 0x1A, 0x02, 0x02, 0x12, 0x34, 0x02, 0x01, 0x00, 0x02, 0x01, 0x00,
        0x30, 0x0E, 0x30, 0x0C, 0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x05, 0x00, 0x05, 0x00])
    // 解析自己產生的 PDU
    var r = BER.Reader(pdu)
    let p = try SNMPClient.parsePDU(&r)
    #expect(p.tag == 0xA0 && p.id == 0x1234 && p.binds.first?.oid == OID("1.3.6.1.2.1.1.5.0")!)
}

@Test func v3CredentialValidation() {
    var c = SNMPCredentials()
    c.version = .v3
    #expect(throws: SNMPError.self) { try SNMPClient(host: 0x7F00_0001, credentials: c) }   // 沒有使用者
    c.user = "u"; c.auth = .sha1; c.authPassword = "short"
    #expect(throws: SNMPError.self) { try SNMPClient(host: 0x7F00_0001, credentials: c) }   // 密碼太短
    c.authPassword = "longenough"; c.priv = .aes128; c.privPassword = "x"
    #expect(throws: SNMPError.self) { try SNMPClient(host: 0x7F00_0001, credentials: c) }
}

@Test func keychainRoundTrip() throws {
    // 用獨立的 service 名稱，不會碰到 App 實際存的項目
    let store = CredentialStore(service: "local.netscanner.test.\(UUID().uuidString)")
    var c = SNMPCredentials()
    c.version = .v3; c.user = "admin"; c.auth = .sha256; c.authPassword = "s3cret-pass"; c.priv = .aes128; c.privPassword = "an0ther-pass"
    defer { store.delete(account: "00:11:22:33:44:55") }
    try store.save(c, account: "00:11:22:33:44:55")
    #expect(store.load(SNMPCredentials.self, account: "00:11:22:33:44:55") == c)
    c.community = "changed"
    try store.save(c, account: "00:11:22:33:44:55")   // 第二次存是更新
    #expect(store.load(SNMPCredentials.self, account: "00:11:22:33:44:55")?.community == "changed")
    store.delete(account: "00:11:22:33:44:55")
    #expect(store.load(SNMPCredentials.self, account: "00:11:22:33:44:55") == nil)
}
