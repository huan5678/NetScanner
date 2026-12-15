import Darwin
import Foundation

/// UDP 沒有連線握手：送出「該協定看得懂」的請求，有回應才算開放。
/// 對方回 ICMP port unreachable 代表關閉；沒回應則無法判斷（可能被防火牆丟掉），一律不列出。
struct UDPProbe: Sendable {
    let service: String
    let payload: [UInt8]
    /// 從回應抽出要顯示的 banner（nil = 只顯示開放）
    let banner: @Sendable ([UInt8]) -> String?
}

extension NetScan {
    static let udpProbes: [UInt16: UDPProbe] = [
        53: UDPProbe(service: "DNS", payload: dnsQuery(name: [], type: 2), banner: { _ in nil }),
        123: UDPProbe(service: "NTP", payload: [0x1B] + [UInt8](repeating: 0, count: 47), banner: { _ in nil }),
        137: UDPProbe(service: "NetBIOS", payload: netbiosStatusQuery, banner: { netbiosName($0) }),
        161: UDPProbe(service: "SNMP", payload: snmpGetSysDescr, banner: { snmpString($0) }),
        1900: UDPProbe(service: "SSDP", payload: Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: ssdp:all\r\n\r\n".utf8),
                       banner: { summarize(Data($0)) }),
        5353: UDPProbe(service: "mDNS", payload: dnsQuery(name: ["_services", "_dns-sd", "_udp", "local"], type: 12), banner: { _ in nil }),
    ]
    public static let udpPorts: [UInt16] = udpProbes.keys.sorted()

    /// 對一台主機的一個 UDP port 送出對應協定的探測封包
    public static func probeUDP(_ ip: UInt32, _ port: UInt16, timeout: TimeInterval) async -> ProbeResult {
        guard let probe = udpProbes[port] else { return .timeout }
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                switch udpExchange(ip, port, probe.payload, timeout: timeout) {
                case .reply(let r): c.resume(returning: .open(probe.banner(r)))
                case .refused: c.resume(returning: .refused)
                case .silent: c.resume(returning: .timeout)
                }
            }
        }
    }

    /// 已連線的 UDP socket 送一次、收一次。收到 ICMP port unreachable 時 recv 會回 ECONNREFUSED。
    // ponytail: 只送一次不重送，封包遺失就當沒回應；需要更準再加重送次數
    enum UDPReply: Equatable { case reply([UInt8]), refused, silent }

    static func udpExchange(_ ip: UInt32, _ port: UInt16, _ payload: [UInt8], timeout: TimeInterval) -> UDPReply {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return .silent }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: ip.bigEndian)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0, DeviceGate.shared.ifOnline({ send(fd, payload, payload.count, 0) }) == payload.count else {
            return errno == ECONNREFUSED ? .refused : .silent
        }
        var buf = [UInt8](repeating: 0, count: 2048)
        let n = recv(fd, &buf, buf.count, 0)
        if n > 0 { return .reply(Array(buf[..<n])) }
        return n < 0 && errno == ECONNREFUSED ? .refused : .silent
    }

    // MARK: - 各協定的封包

    /// 標準 DNS 查詢（遞迴、1 個問題、class IN）
    static func dnsQuery(name labels: [String], type: UInt16) -> [UInt8] {
        var q: [UInt8] = [0x4E, 0x53, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        for l in labels { q.append(UInt8(l.utf8.count)); q += l.utf8 }
        q += [0, UInt8(type >> 8), UInt8(type & 0xFF), 0x00, 0x01]
        return q
    }

    /// NetBIOS NBSTAT 查詢：名稱 "*" 以 NetBIOS 編碼（每個位元組拆成兩個 'A'+半位元組）
    static let netbiosStatusQuery: [UInt8] = {
        var q: [UInt8] = [0x4E, 0x42, 0x00, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0x20]
        for b in [UInt8(ascii: "*")] + [UInt8](repeating: 0, count: 15) { q += [0x41 + (b >> 4), 0x41 + (b & 0x0F)] }
        return q + [0x00, 0x00, 0x21, 0x00, 0x01]
    }()

    /// NBSTAT 回應中第一個名稱（通常就是電腦名稱，如 PATRICK）
    static func netbiosName(_ r: [UInt8]) -> String? {
        // 12 header + 34 名稱 + type/class/TTL/長度 10 = 56；第 56 byte 是名稱數，名稱從 57 開始，每個 15 字元
        guard r.count >= 72, r[56] > 0 else { return nil }
        let s = String(decoding: r[57..<72], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
        return s.isEmpty ? nil : s
    }

    /// SNMPv2c GetRequest（community "public"）查 sysDescr.0（1.3.6.1.2.1.1.1.0）
    static let snmpGetSysDescr: [UInt8] = [
        0x30, 0x29, 0x02, 0x01, 0x01, 0x04, 0x06] + Array("public".utf8) + [
        0xA0, 0x1C, 0x02, 0x04, 0x4E, 0x53, 0x00, 0x01, 0x02, 0x01, 0x00, 0x02, 0x01, 0x00,
        0x30, 0x0E, 0x30, 0x0C, 0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x01, 0x00, 0x05, 0x00,
    ]

    /// 取回應最後一個 OCTET STRING（就是 sysDescr 的值）
    static func snmpString(_ r: [UInt8]) -> String? {
        for i in stride(from: r.count - 2, through: 0, by: -1) where r[i] == 0x04 {
            var len = Int(r[i + 1]), start = i + 2
            if len == 0x81, i + 2 < r.count { len = Int(r[i + 2]); start = i + 3 }
            else if len == 0x82, i + 3 < r.count { len = Int(r[i + 2]) << 8 | Int(r[i + 3]); start = i + 4 }
            guard start + len == r.count else { continue }
            let s = String(decoding: r[start...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : String(s.prefix(80))
        }
        return nil
    }
}
