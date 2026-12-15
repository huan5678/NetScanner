import CommonCrypto
import CryptoKit
import Darwin
import Foundation

public enum SNMPVersion: String, Codable, CaseIterable, Sendable { case v1, v2c, v3 }
public enum SNMPAuthProtocol: String, Codable, CaseIterable, Sendable { case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha512 = "SHA-512" }
public enum SNMPPrivProtocol: String, Codable, CaseIterable, Sendable { case des = "DES", aes128 = "AES-128" }

/// 一台主機的 SNMP 連線設定（存進 Keychain）
public struct SNMPCredentials: Codable, Hashable, Sendable {
    public var version: SNMPVersion = .v2c
    public var port: UInt16 = 161
    public var community = "public"
    public var user = ""
    public var auth: SNMPAuthProtocol?          // nil = noAuthNoPriv
    public var authPassword = ""
    public var priv: SNMPPrivProtocol?          // 需要 auth 才能用
    public var privPassword = ""
    public var contextName = ""
    public init() {}
}

public enum SNMPError: LocalizedError, Equatable {
    case timeout, malformed, badCredentials(String)
    case errorStatus(Int, index: Int)
    case report(String)

    public var errorDescription: String? {
        switch self {
        case .timeout: String(localized: "SNMP 沒有回應（主機、port 或 community／帳號可能不對）")
        case .malformed: String(localized: "收到無法解析的 SNMP 回應")
        case .badCredentials(let s): s
        case .errorStatus(let code, let index): String(localized: "SNMP 錯誤 \(Self.statusName(code))（第 \(index) 個變數）")
        case .report(let s): s
        }
    }

    static func statusName(_ code: Int) -> String {
        let names = ["noError", "tooBig", "noSuchName", "badValue", "readOnly", "genErr", "noAccess", "wrongType",
                     "wrongLength", "wrongEncoding", "wrongValue", "noCreation", "inconsistentValue",
                     "resourceUnavailable", "commitFailed", "undoFailed", "authorizationError", "notWritable",
                     "inconsistentName"]
        return code >= 0 && code < names.count ? names[code] : String(code)
    }
}

/// 同步的 SNMP 用戶端（阻塞式 UDP；請在背景執行緒使用）。
/// 一個實例對應一條 UDP socket，walk 期間重複使用。
public final class SNMPClient: @unchecked Sendable {
    let creds: SNMPCredentials
    let timeout: TimeInterval
    let retries: Int
    private let fd: Int32
    private var nextID: Int32 = Int32.random(in: 1..<0x3FFF_FFFF)
    // SNMPv3 引擎資訊（discovery 取得）
    private var engineID: [UInt8] = []
    private var engineBoots: Int64 = 0
    private var engineTimeBase: Int64 = 0
    private var engineTimeAt = Date()
    private var authKey: [UInt8] = []
    private var privKey: [UInt8] = []
    private var saltCounter = UInt64.random(in: 0..<UInt64.max)

    public init(host: UInt32, credentials: SNMPCredentials, timeout: TimeInterval = 1.5, retries: Int = 2) throws {
        creds = credentials
        self.timeout = timeout
        self.retries = retries
        if creds.version == .v3 {
            guard !creds.user.isEmpty else { throw SNMPError.badCredentials(String(localized: "SNMPv3 需要使用者名稱")) }
            if creds.auth != nil, creds.authPassword.count < 8 {
                throw SNMPError.badCredentials(String(localized: "SNMPv3 驗證密碼至少要 8 個字元"))
            }
            if creds.priv != nil {
                guard creds.auth != nil else { throw SNMPError.badCredentials(String(localized: "SNMPv3 加密必須同時設定驗證")) }
                guard creds.privPassword.count >= 8 else { throw SNMPError.badCredentials(String(localized: "SNMPv3 加密密碼至少要 8 個字元")) }
            }
        }
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw SNMPError.timeout }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = creds.port.bigEndian
        addr.sin_addr = in_addr(s_addr: host.bigEndian)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(fd); throw SNMPError.timeout }
    }

    deinit { close(fd) }

    // MARK: 公開操作

    public func get(_ oids: [OID]) throws -> [SNMPVarBind] {
        try send(pduTag: 0xA0, a: 0, b: 0, oids.map { SNMPVarBind(oid: $0, value: .null) })
    }

    public func getNext(_ oids: [OID]) throws -> [SNMPVarBind] {
        try send(pduTag: 0xA1, a: 0, b: 0, oids.map { SNMPVarBind(oid: $0, value: .null) })
    }

    /// GetBulk（v2c/v3）：non-repeaters = 0
    public func getBulk(_ oid: OID, maxRepetitions: Int) throws -> [SNMPVarBind] {
        try send(pduTag: 0xA5, a: 0, b: Int64(maxRepetitions), [SNMPVarBind(oid: oid, value: .null)])
    }

    /// 逐筆走訪 root 底下的所有 OID。onRow 回傳 false 即停止。
    /// v1 用 GetNext；v2c/v3 用 GetBulk。遇到子樹外、endOfMibView、OID 沒有遞增或達到上限就結束。
    public func walk(_ root: OID, limit: Int = 10_000, onRow: (SNMPVarBind) -> Bool) throws {
        var current = root
        var count = 0
        while count < limit {
            let batch: [SNMPVarBind]
            do {
                batch = creds.version == .v1 ? try getNext([current]) : try getBulk(current, maxRepetitions: 25)
            } catch SNMPError.errorStatus(2, _) where creds.version == .v1 {
                return   // v1 走到底時回 noSuchName
            }
            if batch.isEmpty { return }
            for vb in batch {
                if vb.value == .endOfMibView || !root.isPrefix(of: vb.oid) || vb.oid <= current { return }
                guard onRow(vb) else { return }
                current = vb.oid
                count += 1
                if count >= limit { return }
            }
        }
    }

    // MARK: 送出與接收

    private func send(pduTag: UInt8, a: Int64, b: Int64, _ binds: [SNMPVarBind]) throws -> [SNMPVarBind] {
        if creds.version == .v3 {
            if engineID.isEmpty { try discover() }
            do { return try sendV3(pduTag: pduTag, a: a, b: b, binds) }
            catch SNMPError.report(let oid) where oid == Self.notInTimeWindow {
                return try sendV3(pduTag: pduTag, a: a, b: b, binds)   // 已用 report 內的時間更新，重試一次
            }
        }
        let id = newID()
        let pdu = Self.pdu(tag: pduTag, id: id, a: a, b: b, binds)
        let msg = BER.sequence([BER.integer(creds.version == .v1 ? 0 : 1), BER.octets(Array(creds.community.utf8)), pdu])
        let reply = try exchange(msg) { bytes in
            var r = BER.Reader(bytes)
            var m = try r.readSequence()
            _ = try m.readInt()
            _ = try m.readOctets()
            return try Self.parsePDU(&m).id == id
        }
        var r = BER.Reader(reply)
        var m = try r.readSequence()
        _ = try m.readInt()
        _ = try m.readOctets()
        return try Self.checked(Self.parsePDU(&m))
    }

    /// 送出並等待 isMine 為真的回應；逾時重送
    private func exchange(_ msg: [UInt8], isMine: ([UInt8]) throws -> Bool) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 65535)
        for _ in 0...retries {
            guard DeviceGate.shared.ifOnline({ Darwin.send(fd, msg, msg.count, 0) }) == msg.count else { throw SNMPError.timeout }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let n = recv(fd, &buf, buf.count, 0)
                if n <= 0 { break }
                let reply = Array(buf[..<n])
                if (try? isMine(reply)) == true { return reply }   // 舊請求的遲到回應直接丟掉
            }
        }
        throw SNMPError.timeout
    }

    private func newID() -> Int32 {
        nextID = nextID == Int32.max ? 1 : nextID + 1
        return nextID
    }

    static func pdu(tag: UInt8, id: Int32, a: Int64, b: Int64, _ binds: [SNMPVarBind]) -> [UInt8] {
        BER.sequence([
            BER.integer(Int64(id)), BER.integer(a), BER.integer(b),
            BER.sequence(binds.map { BER.sequence([BER.oid($0.oid), BER.value($0.value)]) }),
        ], tag: tag)
    }

    struct ParsedPDU { let tag: UInt8; let id: Int32; let status: Int; let index: Int; let binds: [SNMPVarBind] }

    static func parsePDU(_ r: inout BER.Reader) throws -> ParsedPDU {
        let t = try r.read()
        var p = BER.Reader(t.content)
        let id = Int32(truncatingIfNeeded: try p.readInt())
        let status = Int(try p.readInt())
        let index = Int(try p.readInt())
        var list = try p.readSequence()
        var binds: [SNMPVarBind] = []
        while !list.atEnd {
            var vb = try list.readSequence()
            let oid = try BER.decodeOID(try vb.expect(0x06))
            let v = try vb.read()
            binds.append(SNMPVarBind(oid: oid, value: try BER.decodeValue(tag: v.tag, v.content)))
        }
        return ParsedPDU(tag: t.tag, id: id, status: status, index: index, binds: binds)
    }

    static func checked(_ p: ParsedPDU) throws -> [SNMPVarBind] {
        if p.status != 0 { throw SNMPError.errorStatus(p.status, index: p.index) }
        return p.binds
    }

    // MARK: SNMPv3（USM，RFC 3414 / 3826 / 7860）

    static let usmStats = OID([1, 3, 6, 1, 6, 3, 15, 1, 1])
    static let notInTimeWindow = "1.3.6.1.6.3.15.1.1.2.0"

    /// 送出空的 GET 取得對方的 engineID / boots / time，然後依 engineID 算出驗證與加密金鑰
    private func discover() throws {
        let id = newID()
        let msgID = newID()
        let pdu = Self.pdu(tag: 0xA0, id: id, a: 0, b: 0, [])
        let msg = Self.v3Message(msgID: msgID, flags: 0x04, usm: Self.usm(engineID: [], boots: 0, time: 0, user: [], auth: [], priv: []),
                                 scoped: BER.sequence([BER.octets([]), BER.octets([]), pdu]))
        let reply = try exchange(msg) { try Self.v3MsgID($0) == msgID }
        let parsed = try Self.parseV3(reply)
        guard !parsed.engineID.isEmpty else { throw SNMPError.malformed }
        engineID = parsed.engineID
        updateTime(boots: parsed.boots, time: parsed.time)
        if let auth = creds.auth {
            authKey = Self.localizedKey(password: creds.authPassword, engineID: engineID, auth)
            if creds.priv != nil { privKey = Self.localizedKey(password: creds.privPassword, engineID: engineID, auth) }
        }
    }

    private func updateTime(boots: Int64, time: Int64) {
        engineBoots = boots
        engineTimeBase = time
        engineTimeAt = Date()
    }

    private var engineTime: Int64 { engineTimeBase + Int64(Date().timeIntervalSince(engineTimeAt)) }

    private func sendV3(pduTag: UInt8, a: Int64, b: Int64, _ binds: [SNMPVarBind]) throws -> [SNMPVarBind] {
        let id = newID(), msgID = newID()
        let pdu = Self.pdu(tag: pduTag, id: id, a: a, b: b, binds)
        var scoped = BER.sequence([BER.octets(engineID), BER.octets(Array(creds.contextName.utf8)), pdu])
        var flags: UInt8 = 0x04
        var privParams: [UInt8] = []
        let boots = engineBoots, time = engineTime
        if let priv = creds.priv {
            flags |= 0x03
            saltCounter &+= 1
            (scoped, privParams) = try Self.encrypt(scoped, priv, key: privKey, boots: boots, time: time, salt: saltCounter)
            scoped = BER.octets(scoped)
        } else if creds.auth != nil {
            flags |= 0x01
        }
        let authLen = creds.auth.map(Self.authParamLength) ?? 0
        let usm = Self.usm(engineID: engineID, boots: boots, time: time, user: Array(creds.user.utf8),
                           auth: [UInt8](repeating: 0, count: authLen), priv: privParams)
        var msg = Self.v3Message(msgID: msgID, flags: flags, usm: usm, scoped: scoped)
        if let auth = creds.auth {
            // 簽章：整個訊息（驗證欄位先填 0）做 HMAC，取前 N byte 填回
            let offset = try Self.authParamsRange(in: msg)
            let mac = Self.hmac(auth, key: authKey, msg)
            msg.replaceSubrange(offset, with: mac.prefix(authLen))
        }
        let reply = try exchange(msg) { try Self.v3MsgID($0) == msgID }
        var parsed = try Self.parseV3(reply)
        if parsed.boots > 0 || parsed.time > 0 { updateTime(boots: parsed.boots, time: parsed.time) }
        if let auth = creds.auth, parsed.flags & 0x01 != 0 {
            var check = reply
            check.replaceSubrange(parsed.authRange, with: [UInt8](repeating: 0, count: parsed.authRange.count))
            guard Self.hmac(auth, key: authKey, check).prefix(parsed.authRange.count).elementsEqual(reply[parsed.authRange]) else {
                throw SNMPError.badCredentials(String(localized: "SNMPv3 回應簽章不符"))
            }
        }
        if parsed.flags & 0x02 != 0, let priv = creds.priv, let enc = parsed.encrypted {
            let plain = try Self.decrypt(enc, priv, key: privKey, boots: parsed.boots, time: parsed.time, privParams: parsed.privParams)
            var r = BER.Reader(plain)
            parsed.scoped = try r.readSequence()
        }
        guard var s = parsed.scoped else { throw SNMPError.malformed }
        _ = try s.readOctets()
        _ = try s.readOctets()
        let p = try Self.parsePDU(&s)
        if p.tag == 0xA8 { throw Self.reportError(p.binds.first?.oid) }
        return try Self.checked(p)
    }

    static func reportError(_ oid: OID?) -> SNMPError {
        guard let oid, usmStats.isPrefix(of: oid), oid.parts.count > 9 else {
            return .report(String(localized: "SNMPv3 回報錯誤：\(oid?.description ?? "-")"))
        }
        switch oid.parts[9] {
        case 1: return .badCredentials(String(localized: "裝置不支援這個安全等級"))
        case 2: return .report(notInTimeWindow)
        case 3: return .badCredentials(String(localized: "SNMPv3 使用者不存在"))
        case 5: return .badCredentials(String(localized: "SNMPv3 驗證密碼或演算法不對"))
        case 6: return .badCredentials(String(localized: "SNMPv3 加密密碼或演算法不對"))
        default: return .report(String(localized: "SNMPv3 回報錯誤：\(oid.description)"))
        }
    }

    static func usm(engineID: [UInt8], boots: Int64, time: Int64, user: [UInt8], auth: [UInt8], priv: [UInt8]) -> [UInt8] {
        BER.sequence([BER.octets(engineID), BER.integer(boots), BER.integer(time), BER.octets(user), BER.octets(auth), BER.octets(priv)])
    }

    static func v3Message(msgID: Int32, flags: UInt8, usm: [UInt8], scoped: [UInt8]) -> [UInt8] {
        BER.sequence([
            BER.integer(3),
            BER.sequence([BER.integer(Int64(msgID)), BER.integer(65507), BER.octets([flags]), BER.integer(3)]),
            BER.octets(usm),
            scoped,
        ])
    }

    static func v3MsgID(_ msg: [UInt8]) throws -> Int32 {
        var r = BER.Reader(msg)
        var m = try r.readSequence()
        guard try m.readInt() == 3 else { throw SNMPError.malformed }
        var h = try m.readSequence()
        return Int32(truncatingIfNeeded: try h.readInt())
    }

    struct ParsedV3 {
        var flags: UInt8, engineID: [UInt8], boots: Int64, time: Int64
        var authRange: Range<Int>, privParams: [UInt8]
        var scoped: BER.Reader?, encrypted: [UInt8]?
    }

    static func parseV3(_ msg: [UInt8]) throws -> ParsedV3 {
        do {
            var r = BER.Reader(msg)
            var m = try r.readSequence()
            _ = try m.readInt()
            var h = try m.readSequence()
            _ = try h.readInt(); _ = try h.readInt()
            let flags = try h.readOctets().first ?? 0
            var u = BER.Reader(try m.expect(0x04))
            var usm = try u.readSequence()
            let engineID = try usm.readOctets()
            let boots = try usm.readInt(), time = try usm.readInt()
            _ = try usm.readOctets()
            let auth = try usm.expect(0x04)
            let priv = try usm.readOctets()
            let next = try m.read()
            return ParsedV3(flags: flags, engineID: engineID, boots: boots, time: time,
                            authRange: auth.startIndex..<auth.endIndex, privParams: priv,
                            scoped: next.tag == 0x30 ? BER.Reader(next.content) : nil,
                            encrypted: next.tag == 0x04 ? Array(next.content) : nil)
        } catch is BERError { throw SNMPError.malformed }
    }

    static func authParamsRange(in msg: [UInt8]) throws -> Range<Int> { try parseV3(msg).authRange }

    static func authParamLength(_ a: SNMPAuthProtocol) -> Int {
        switch a { case .md5, .sha1: 12; case .sha256: 24; case .sha512: 48 }
    }

    static func digest(_ a: SNMPAuthProtocol, _ data: [UInt8]) -> [UInt8] {
        switch a {
        case .md5: Array(Insecure.MD5.hash(data: data))
        case .sha1: Array(Insecure.SHA1.hash(data: data))
        case .sha256: Array(SHA256.hash(data: data))
        case .sha512: Array(SHA512.hash(data: data))
        }
    }

    static func hmac(_ a: SNMPAuthProtocol, key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        let k = SymmetricKey(data: key)
        switch a {
        case .md5: return Array(HMAC<Insecure.MD5>.authenticationCode(for: data, using: k))
        case .sha1: return Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: k))
        case .sha256: return Array(HMAC<SHA256>.authenticationCode(for: data, using: k))
        case .sha512: return Array(HMAC<SHA512>.authenticationCode(for: data, using: k))
        }
    }

    /// RFC 3414 A.2：密碼重複填滿 1MB 後雜湊，再與 engineID 組合做 localization
    static func localizedKey(password: String, engineID: [UInt8], _ a: SNMPAuthProtocol) -> [UInt8] {
        let pw = Array(password.utf8)
        var expanded = [UInt8](repeating: 0, count: 1_048_576)
        for i in expanded.indices { expanded[i] = pw[i % pw.count] }
        let ku = digest(a, expanded)
        return digest(a, ku + engineID + ku)
    }

    /// DES-CBC（RFC 3414 8.1.1）或 AES-128-CFB（RFC 3826）。回傳（密文, privParameters）
    static func encrypt(_ plain: [UInt8], _ p: SNMPPrivProtocol, key: [UInt8], boots: Int64, time: Int64, salt: UInt64) throws -> ([UInt8], [UInt8]) {
        switch p {
        case .des:
            let saltBytes = Self.be32(UInt32(truncatingIfNeeded: boots)) + Self.be32(UInt32(truncatingIfNeeded: salt))
            let iv = zip(key[8..<16], saltBytes).map { $0 ^ $1 }
            var padded = plain
            if padded.count % 8 != 0 { padded += [UInt8](repeating: 0, count: 8 - padded.count % 8) }
            return (try crypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCMode(kCCModeCBC), Array(key[0..<8]), iv, padded), saltBytes)
        case .aes128:
            let saltBytes = withUnsafeBytes(of: salt.bigEndian, Array.init)
            let iv = Self.be32(UInt32(truncatingIfNeeded: boots)) + Self.be32(UInt32(truncatingIfNeeded: time)) + saltBytes
            return (try crypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCMode(kCCModeCFB), Array(key[0..<16]), iv, plain), saltBytes)
        }
    }

    static func decrypt(_ cipher: [UInt8], _ p: SNMPPrivProtocol, key: [UInt8], boots: Int64, time: Int64, privParams: [UInt8]) throws -> [UInt8] {
        guard privParams.count == 8 else { throw SNMPError.malformed }
        switch p {
        case .des:
            guard cipher.count % 8 == 0 else { throw SNMPError.malformed }
            let iv = zip(key[8..<16], privParams).map { $0 ^ $1 }
            return try crypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmDES), CCMode(kCCModeCBC), Array(key[0..<8]), iv, cipher)
        case .aes128:
            let iv = Self.be32(UInt32(truncatingIfNeeded: boots)) + Self.be32(UInt32(truncatingIfNeeded: time)) + privParams
            return try crypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCMode(kCCModeCFB), Array(key[0..<16]), iv, cipher)
        }
    }

    static func crypt(_ op: CCOperation, _ alg: CCAlgorithm, _ mode: CCMode, _ key: [UInt8], _ iv: [UInt8], _ input: [UInt8]) throws -> [UInt8] {
        var ref: CCCryptorRef?
        guard CCCryptorCreateWithMode(op, mode, alg, CCPadding(ccNoPadding), iv, key, key.count, nil, 0, 0, 0, &ref) == kCCSuccess,
              let ref else { throw SNMPError.malformed }
        defer { CCCryptorRelease(ref) }
        var out = [UInt8](repeating: 0, count: input.count + 16)
        var moved = 0
        guard CCCryptorUpdate(ref, input, input.count, &out, out.count, &moved) == kCCSuccess else { throw SNMPError.malformed }
        return Array(out[..<moved])
    }

    static func be32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
}

/// 常用 MIB-II 名稱（不解析 MIB 檔）。名稱取最長相符的前綴，其餘以 .x 接在後面。
public enum SNMPNames {
    public static let shortcuts: [(name: String, oid: String)] = [
        ("mib-2", "1.3.6.1.2.1"), ("system", "1.3.6.1.2.1.1"), ("interfaces", "1.3.6.1.2.1.2"),
        ("ifXTable", "1.3.6.1.2.1.31.1.1"), ("ipAddrTable", "1.3.6.1.2.1.4.20"), ("host", "1.3.6.1.2.1.25"),
        ("enterprises", "1.3.6.1.4.1"),
    ]

    static let table: [[UInt32]: String] = {
        var t: [String: String] = [
            "1.3.6.1.2.1": "mib-2", "1.3.6.1.4.1": "enterprises",
            "1.3.6.1.2.1.1": "system", "1.3.6.1.2.1.1.1": "sysDescr", "1.3.6.1.2.1.1.2": "sysObjectID",
            "1.3.6.1.2.1.1.3": "sysUpTime", "1.3.6.1.2.1.1.4": "sysContact", "1.3.6.1.2.1.1.5": "sysName",
            "1.3.6.1.2.1.1.6": "sysLocation", "1.3.6.1.2.1.1.7": "sysServices",
            "1.3.6.1.2.1.2.1": "ifNumber", "1.3.6.1.2.1.2.2": "ifTable",
            "1.3.6.1.2.1.4.20.1.1": "ipAdEntAddr", "1.3.6.1.2.1.4.20.1.2": "ipAdEntIfIndex",
            "1.3.6.1.2.1.4.20.1.3": "ipAdEntNetMask", "1.3.6.1.2.1.25.1.1": "hrSystemUptime",
            "1.3.6.1.2.1.25.1.5": "hrSystemNumUsers", "1.3.6.1.2.1.25.1.6": "hrSystemProcesses",
            "1.3.6.1.2.1.25.2.3.1.3": "hrStorageDescr", "1.3.6.1.2.1.25.2.3.1.4": "hrStorageAllocationUnits",
            "1.3.6.1.2.1.25.2.3.1.5": "hrStorageSize", "1.3.6.1.2.1.25.2.3.1.6": "hrStorageUsed",
        ]
        let ifEntry = ["ifIndex", "ifDescr", "ifType", "ifMtu", "ifSpeed", "ifPhysAddress", "ifAdminStatus",
                       "ifOperStatus", "ifLastChange", "ifInOctets", "ifInUcastPkts", "ifInNUcastPkts", "ifInDiscards",
                       "ifInErrors", "ifInUnknownProtos", "ifOutOctets", "ifOutUcastPkts", "ifOutNUcastPkts",
                       "ifOutDiscards", "ifOutErrors", "ifOutQLen", "ifSpecific"]
        for (i, n) in ifEntry.enumerated() { t["1.3.6.1.2.1.2.2.1.\(i + 1)"] = n }
        let ifX = [1: "ifName", 6: "ifHCInOctets", 10: "ifHCOutOctets", 15: "ifHighSpeed", 18: "ifAlias"]
        for (i, n) in ifX { t["1.3.6.1.2.1.31.1.1.1.\(i)"] = n }
        var out: [[UInt32]: String] = [:]
        for (k, v) in t { out[OID(k)!.parts] = v }
        return out
    }()

    public static func name(for oid: OID) -> String {
        var n = oid.parts.count
        while n >= 2 {
            if let name = table[Array(oid.parts.prefix(n))] {
                let rest = oid.parts.dropFirst(n).map(String.init)
                return ([name] + rest).joined(separator: ".")
            }
            n -= 1
        }
        return oid.description
    }
}
