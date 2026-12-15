import Darwin
import Foundation
import Network
import os
import SystemConfiguration

let scanLog = Logger(subsystem: "local.netscanner", category: "scan")

public enum NetScan {
    public static let services: [UInt16: String] = [
        21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS", 80: "HTTP", 88: "Kerberos",
        110: "POP3", 111: "RPC", 135: "MS-RPC", 139: "NetBIOS", 143: "IMAP", 389: "LDAP",
        443: "HTTPS", 445: "SMB", 465: "SMTPS", 515: "LPD", 548: "AFP", 554: "RTSP", 587: "SMTP",
        631: "IPP", 636: "LDAPS", 993: "IMAPS", 995: "POP3S", 1433: "MSSQL", 1521: "Oracle",
        1883: "MQTT", 2049: "NFS", 3000: "HTTP-dev", 3306: "MySQL", 3389: "RDP", 4899: "Radmin",
        5000: "UPnP/HTTP", 5432: "PostgreSQL", 5900: "VNC", 6379: "Redis", 7000: "AirPlay",
        8000: "HTTP-alt", 8008: "HTTP-alt", 8080: "HTTP-proxy", 8443: "HTTPS-alt", 8888: "HTTP-alt",
        9000: "HTTP-alt", 9100: "Printer (JetDirect)", 27017: "MongoDB", 32400: "Plex",
        49152: "UPnP", 62078: "iPhone Sync", 502: "Modbus",
    ]
    public static let defaultPorts = services.keys.sorted()
    /// ping 不回的主機，用這幾個 port 再敲一次（RST 也算存活）
    static let discoveryPorts: [UInt16] = [80, 443, 22, 445, 139, 62078, 7000, 5000, 9100, 8080]
    static let httpPorts: Set<UInt16> = [80, 3000, 5000, 7000, 8000, 8008, 8080, 8888, 9000]

    public static func serviceName(_ port: UInt16) -> String { services[port] ?? String(localized: "未知") }

    // MARK: - 解析輸入

    /// 支援 `192.168.0.5`、`192.168.0.90-110`、`10.0.0.1-10.0.0.50`、`192.168.0.0/24`，以逗號分隔。
    public static func parseRange(_ text: String, limit: Int = 65536) throws -> [UInt32] {
        var out: [UInt32] = []
        var seen = Set<UInt32>()
        // 先把 `a - b`、`a / 24` 的空白收掉，再以逗號、空白、換行切段
        let compact = text.replacingOccurrences(of: #"\s*([-/])\s*"#, with: "$1", options: .regularExpression)
        for raw in compact.split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace }) {
            let part = String(raw)
            if part.isEmpty { continue }
            let bad = ScanError.badRange(part)
            let range: ClosedRange<UInt32>
            if let slash = part.firstIndex(of: "/") {
                guard let base = IPv4.parse(part[..<slash]),
                      let bits = Int(part[part.index(after: slash)...]), (0...32).contains(bits)
                else { throw bad }
                let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
                let net = base & mask, bc = net | ~mask
                range = bits >= 31 ? net...bc : (net + 1)...(bc - 1)   // 排除網路位址與廣播
            } else if let dash = part.firstIndex(of: "-") {
                let l = part[..<dash].trimmingCharacters(in: .whitespaces)
                let r = part[part.index(after: dash)...].trimmingCharacters(in: .whitespaces)
                guard let start = IPv4.parse(l) else { throw bad }
                let end: UInt32
                if let full = IPv4.parse(r) { end = full }
                else if let last = UInt8(r) { end = start & 0xFFFF_FF00 | UInt32(last) }
                else { throw bad }
                guard start <= end else { throw bad }
                range = start...end
            } else {
                guard let ip = IPv4.parse(part) else { throw bad }
                range = ip...ip
            }
            guard out.count + range.count <= limit else { throw ScanError.tooMany(limit) }
            for ip in range where seen.insert(ip).inserted { out.append(ip) }
        }
        guard !out.isEmpty else { throw ScanError.badRange(text) }
        return out
    }

    /// CIDR 的 IP 不是網段開頭時（例如 192.168.1.5/24），回傳實際會掃的網段，給畫面提醒並一鍵改正
    public struct CIDRFix: Equatable, Sendable {
        public let given: String     // 192.168.1.5/24
        public let network: String   // 192.168.1.0/24
        public let first: String, last: String   // 實際掃描的頭尾（已排除網路位址與廣播）
    }

    public static func cidrFixes(_ text: String) -> [CIDRFix] {
        let compact = text.replacingOccurrences(of: #"\s*([-/])\s*"#, with: "$1", options: .regularExpression)
        return compact.split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace }).compactMap { raw in
            guard let slash = raw.firstIndex(of: "/"), let base = IPv4.parse(raw[..<slash]),
                  let bits = Int(raw[raw.index(after: slash)...]), (0..<32).contains(bits) else { return nil }
            let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - bits)
            let net = base & mask, bc = net | ~mask
            guard base != net else { return nil }
            let (lo, hi) = bits >= 31 ? (net, bc) : (net + 1, bc - 1)
            return CIDRFix(given: String(raw), network: "\(IPv4.string(net))/\(bits)",
                           first: IPv4.string(lo), last: IPv4.string(hi))
        }
    }

    /// 空字串 = 常用 port；否則如 `22,80-90,3389`
    public static func parsePorts(_ text: String) throws -> [UInt16] {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return defaultPorts }
        var set = Set<UInt16>()
        for part in t.split(separator: ",") {
            let b = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { UInt16($0.trimmingCharacters(in: .whitespaces)) }
            guard (1...2).contains(b.count), let lo = b[0], let hi = b[b.count - 1], lo > 0, lo <= hi
            else { throw ScanError.badPorts(String(part)) }
            set.formUnion(lo...hi)
        }
        return set.sorted()
    }

    public static func normalizeMAC(_ s: String) -> String? {
        let parts = s.split(separator: ":")
        guard parts.count == 6 else { return nil }
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// 本機第一個 en* 介面的子網，當作預設輸入
    public static func localSubnet() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        // 先用系統預設路由走的介面（真正的區網），沒有才退回第一個 en*；避免選到 VM、VPN 的虛擬網段
        let primary = (SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any])?["PrimaryInterface"] as? String
        let all = Array(sequence(first: first, next: { $0.pointee.ifa_next }))
        let ordered = all.filter { String(cString: $0.pointee.ifa_name) == primary } + all
        for p in ordered {
            let i = p.pointee
            let name = String(cString: i.ifa_name)
            guard name == primary || name.hasPrefix("en"),
                  i.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP),
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET),
                  let m = i.ifa_netmask else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let bits = max(mask.nonzeroBitCount, 16)   // ponytail: 大於 /16 的網段只預填 /16，避免一按就掃幾百萬個
            let m2: UInt32 = ~UInt32(0) << (32 - bits)
            return "\(IPv4.string(ip & m2))/\(bits)"
        }
        return nil
    }

    /// 本機直接連著的區網（有廣播位址的介面；不含 loopback 與 VPN 這類點對點介面）。
    /// 只有這些網段裡的設備能用 ARP 拿到 MAC。
    public static func onLinkNetworks() -> [(net: UInt32, mask: UInt32)] {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { p in
            let i = p.pointee
            guard i.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK | IFF_POINTOPOINT | IFF_BROADCAST) == UInt32(IFF_UP | IFF_BROADCAST),
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), let m = i.ifa_netmask else { return nil }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return (ip & mask, mask)
        }
    }

    /// 有任何一個位址不在本機區網（要經過路由器或 VPN）
    public static func hasOffLinkTargets(_ ips: [UInt32], networks: [(net: UInt32, mask: UInt32)]) -> Bool {
        ips.contains { ip in ip >> 24 != 127 && !networks.contains { ip & $0.mask == $0.net } }   // 127.x 是本機
    }

    // MARK: - 探測

    /// 單一 ICMP datagram socket（macOS 免 root）一次送出全部 echo，收集回覆來源。
    public static func pingSweep(_ ips: [UInt32], wait: TimeInterval = 1.5) async -> Set<UInt32> {
        await withCheckedContinuation { c in
            Thread.detachNewThread { c.resume(returning: pingBlocking(ips, wait)) }
        }
    }

    static func pingBlocking(_ ips: [UInt32], _ wait: TimeInterval) -> Set<UInt32> {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let targets = Set(ips)
        let ident = UInt16(truncatingIfNeeded: getpid())
        var alive = Set<UInt32>()
        var buf = [UInt8](repeating: 0, count: 1500)
        let addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)

        func send(_ ip: UInt32, seq: UInt16) {
            var pkt: [UInt8] = [8, 0, 0, 0, UInt8(ident >> 8), UInt8(ident & 255), UInt8(seq >> 8), UInt8(seq & 255)]
                + [UInt8](repeating: 0x42, count: 16)
            let ck = checksum(pkt)
            pkt[2] = UInt8(ck >> 8); pkt[3] = UInt8(ck & 255)
            var addr = sockaddr_in()
            addr.sin_len = UInt8(addrLen)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr = in_addr(s_addr: ip.bigEndian)
            _ = pkt.withUnsafeBytes { raw in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, raw.baseAddress, raw.count, 0, $0, addrLen) }
                }
            }
        }

        func receive(_ flags: Int32) -> Bool {
            var from = sockaddr_in()
            var len = addrLen
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, flags, $0, &len) }
            }
            guard n > 0 else { return false }
            let off = buf[0] >> 4 == 4 ? Int(buf[0] & 0x0F) * 4 : 0   // macOS 會附上 IP header
            if n > off, buf[off] == 0 {   // type 0 = echo reply
                let ip = UInt32(bigEndian: from.sin_addr.s_addr)
                if targets.contains(ip) { alive.insert(ip) }
            }
            return true
        }

        for (i, ip) in ips.enumerated() {
            guard DeviceGate.shared.ifOnline({ send(ip, seq: UInt16(truncatingIfNeeded: i)) }) != nil else { return alive }
            if i % 32 == 31 { while receive(MSG_DONTWAIT) {} }   // 邊送邊收，避免接收緩衝區溢出
        }
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline { _ = receive(0) }
        return alive
    }

    static func checksum(_ b: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < b.count { sum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
        if i < b.count { sum += UInt32(b[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    private static let probeQueue = DispatchQueue(label: "netscanner.probe")

    /// TCP connect。所有 callback 都在同一個 serial queue，所以 `done` 不需要鎖。
    public static func probe(_ ip: String, _ port: UInt16, timeout: TimeInterval,
                             grabBanner: Bool = false, bannerWait: TimeInterval = 1) async -> ProbeResult {
        guard DeviceGate.shared.online, !Task.isCancelled, let nwPort = NWEndpoint.Port(rawValue: port) else { return .timeout }
        return await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: .tcp)
            let flags = ProbeFlags()
            @Sendable func finish(_ r: ProbeResult) {
                guard !flags.done else { return }
                flags.done = true
                conn.cancel()
                cont.resume(returning: r)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    flags.connected = true
                    guard grabBanner else { return finish(.open(nil)) }
                    if httpPorts.contains(port) {
                        DeviceGate.shared.ifOnline { conn.send(content: Data("HEAD / HTTP/1.0\r\nHost: \(ip)\r\n\r\n".utf8), completion: .idempotent) }
                    }
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, _ in
                        finish(.open(data.flatMap(summarize)))
                    }
                    probeQueue.asyncAfter(deadline: .now() + bannerWait) { finish(.open(nil)) }
                case .waiting(let e), .failed(let e):
                    if case .posix(.ECONNREFUSED) = e { finish(.refused) } else { finish(.timeout) }
                default:
                    break
                }
            }
            probeQueue.asyncAfter(deadline: .now() + timeout) { if !flags.connected { finish(.timeout) } }
            if DeviceGate.shared.ifOnline({ conn.start(queue: probeQueue) }) == nil { finish(.timeout) }
        }
    }

    /// banner 取 `Server:` 標頭，否則第一行
    static func summarize(_ d: Data) -> String? {
        let text = String(decoding: d, as: UTF8.self)
        guard !text.contains("\u{FFFD}") else { return nil }   // 二進位協定，不顯示
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let pick = lines.first { $0.lowercased().hasPrefix("server:") } ?? lines.first
        let s = String((pick ?? "").filter { !$0.isASCII || (" "..."~").contains($0) }.prefix(80))
        return s.isEmpty ? nil : s
    }

    // MARK: - MAC / 名稱

    /// 先在程式內用 sysctl 讀 ARP 表；讀不到才退回執行 `arp -an`。
    /// 另外啟動的 arp 不一定算在 NetScanner 名下：macOS 可能把它當成沒有「區域網路」權限的程式，讀出來是空的。
    public static func arpTable() async -> [UInt32: String] {
        let direct = arpTableSysctl()
        if !direct.isEmpty { return direct }
        return parseARP(await run("/usr/sbin/arp", ["-an"]))
    }

    /// 路由表裡有連結層位址（RTF_LLINFO）的 IPv4 項目＝ARP 表
    static func arpTableSysctl() -> [UInt32: String] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        return parseRouteDump(Array(buf.prefix(len)))
    }

    /// 每筆是 rt_msghdr，後面接目的位址（sockaddr_in）與閘道（sockaddr_dl，裡面是 MAC）
    static func parseRouteDump(_ buf: [UInt8]) -> [UInt32: String] {
        var out: [UInt32: String] = [:]
        let hdr = MemoryLayout<rt_msghdr>.size
        let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + hdr <= raw.count {
                let msglen = Int(raw.loadUnaligned(fromByteOffset: off, as: rt_msghdr.self).rtm_msglen)
                guard msglen > 0, off + msglen <= raw.count else { break }
                defer { off += msglen }
                var p = off + hdr
                guard p + MemoryLayout<sockaddr_in>.size <= off + msglen else { continue }
                let sin = raw.loadUnaligned(fromByteOffset: p, as: sockaddr_in.self)
                guard sin.sin_family == sa_family_t(AF_INET) else { continue }
                let saLen = Int(sin.sin_len)
                p += saLen > 0 ? ((saLen - 1) | 3) + 1 : 4   // sockaddr 以 4 bytes 對齊
                guard p + dataOffset <= off + msglen else { continue }
                let sdl = raw.loadUnaligned(fromByteOffset: p, as: sockaddr_dl.self)
                guard sdl.sdl_family == sa_family_t(AF_LINK), sdl.sdl_alen == 6 else { continue }
                let macStart = p + dataOffset + Int(sdl.sdl_nlen)
                guard macStart + 6 <= off + msglen else { continue }
                let bytes = (0..<6).map { raw[macStart + $0] }
                guard bytes.contains(where: { $0 != 0 }) else { continue }   // 還沒解析完成的項目
                out[UInt32(bigEndian: sin.sin_addr.s_addr)] = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
            }
        }
        return out
    }

    /// 執行系統指令並回傳 stdout（失敗回傳空字串）
    static func run(_ path: String, _ args: [String]) async -> String {
        await withCheckedContinuation { c in
            Thread.detachNewThread {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return c.resume(returning: "") }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    /// `? (192.168.0.1) at 0:1b:78:1d:64:6f on en0 ifscope [ethernet]`
    public static func parseARP(_ text: String) -> [UInt32: String] {
        var m: [UInt32: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let o = line.firstIndex(of: "("), let c = line.firstIndex(of: ")"), o < c,
                  let ip = IPv4.parse(line[line.index(after: o)..<c]) else { continue }
            let words = line[c...].split(separator: " ")
            guard let at = words.firstIndex(of: "at"), at + 1 < words.count,
                  let mac = normalizeMAC(String(words[at + 1])) else { continue }
            m[ip] = mac
        }
        return m
    }

    /// 反查 DNS（系統也會透過 mDNS 查 .local 名稱）
    public static func hostName(_ ip: UInt32) async -> String? {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                guard DeviceGate.shared.online else { return c.resume(returning: nil) }
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_addr = in_addr(s_addr: ip.bigEndian)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let r = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
                    }
                }
                let name = r == 0 ? host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : nil
                c.resume(returning: name.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 })
            }
        }
    }

    // MARK: - 整體流程

    /// ping → TCP 探測存活 → ARP/名稱 → 對存活主機掃 port。結果以事件串流回傳；取消迭代即停止。
    public static func scan(ips: [UInt32], ports: [UInt16], timeout: TimeInterval = 1,
                            concurrency: Int = 256) -> AsyncStream<ScanEvent> {
        AsyncStream { cont in
            let task = Task {
                guard DeviceGate.shared.online else { return cont.finish() }
                let state = ScanState(cont)
                let targets = Set(ips)

                await state.phase(String(localized: "Ping 掃描中…"), 0)
                for ip in await pingSweep(ips) { await state.markAlive(ip) }

                let pinged = await Set(state.aliveIPs())
                let probes = ips.filter { !pinged.contains($0) }.flatMap { ip in discoveryPorts.map { (ip, $0) } }
                await state.phase(String(localized: "探測主機中…"), 0.1)
                await forEachConcurrent(probes, limit: concurrency) { ip, port in
                    if await probe(IPv4.string(ip), port, timeout: timeout) != .timeout { await state.markAlive(ip) }
                    await state.tick(of: probes.count, from: 0.1, to: 0.4)
                }
                if Task.isCancelled { return cont.finish() }

                await state.phase(String(localized: "讀取 MAC 與名稱…"), 0.4)
                let arp = await arpTable()
                scanLog.notice("ARP table: \(arp.count, privacy: .public) entries, \(arp.keys.filter { targets.contains($0) }.count, privacy: .public) in range")
                if arp.isEmpty { cont.yield(.arpUnavailable) }
                for (ip, mac) in arp where targets.contains(ip) {
                    await state.markAlive(ip)   // 有 ARP 回應就代表在線，即使擋了 ping
                    await state.setMAC(ip, mac, VendorDB.shared.lookup(mac))
                }

                let alive = await state.aliveIPs()
                let pairs = alive.flatMap { ip in ports.map { (ip, $0) } }
                await state.phase(String(localized: "掃描 port 中…"), 0.45)
                async let names: Void = forEachConcurrent(alive, limit: 32) { ip in
                    if let n = await hostName(ip) { await state.setName(ip, n) }
                }
                // UDP 探測是阻塞式 socket，跑在 GCD 執行緒上，所以並行數壓低
                let udpPairs = alive.flatMap { ip in udpPorts.map { (ip, $0) } }
                async let udp: Void = forEachConcurrent(udpPairs, limit: 32) { ip, port in
                    guard case .open(let banner) = await probeUDP(ip, port, timeout: timeout) else { return }
                    await state.addPort(ip, OpenPort(port: port, transport: .udp, service: udpProbes[port]!.service, banner: banner))
                    // NetBIOS 回應的是 Windows 電腦名稱，DNS 反查不到名字時拿來當名稱
                    if port == 137, let banner { await state.setNameIfMissing(ip, banner) }
                }
                await forEachConcurrent(pairs, limit: concurrency) { ip, port in
                    if case .open(var banner) = await probe(IPv4.string(ip), port, timeout: timeout, grabBanner: true) {
                        if port == 502 { banner = await modbusBanner(ip, timeout: timeout + 1) ?? banner }   // 讀廠商／型號
                        await state.addPort(ip, OpenPort(port: port, service: serviceName(port), banner: banner))
                    }
                    await state.tick(of: pairs.count, from: 0.45, to: 1)
                }
                await udp
                await names
                cont.yield(.progress(1, Task.isCancelled ? String(localized: "已停止") : String(localized: "完成")))
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func forEachConcurrent<T: Sendable>(_ items: [T], limit: Int,
                                                _ body: @escaping @Sendable (T) async -> Void) async {
        await withTaskGroup(of: Void.self) { g in
            var it = items.makeIterator()
            for _ in 0..<limit { guard let x = it.next() else { break }; g.addTask { await body(x) } }
            while await g.next() != nil {
                if !Task.isCancelled, let x = it.next() { g.addTask { await body(x) } }
            }
        }
    }
}

/// 只在 probeQueue（serial）上讀寫，所以不需要鎖
final class ProbeFlags: @unchecked Sendable {
    var done = false, connected = false
}

actor ScanState {
    let cont: AsyncStream<ScanEvent>.Continuation
    var hosts: [UInt32: ScanHost] = [:]
    var done = 0
    var label = ""

    init(_ cont: AsyncStream<ScanEvent>.Continuation) { self.cont = cont }

    func phase(_ l: String, _ p: Double) { label = l; done = 0; cont.yield(.progress(p, l)) }

    func tick(of total: Int, from a: Double, to b: Double) {
        done += 1
        if done % 16 == 0 || done == total {
            cont.yield(.progress(a + (b - a) * Double(done) / Double(max(total, 1)), label))
        }
    }

    func aliveIPs() -> [UInt32] { hosts.keys.sorted() }

    func markAlive(_ ip: UInt32) {
        guard hosts[ip] == nil else { return }
        hosts[ip] = ScanHost(ipValue: ip)
        emit(ip)
    }

    func setMAC(_ ip: UInt32, _ mac: String, _ vendor: String?) {
        hosts[ip]?.mac = mac
        hosts[ip]?.vendor = vendor
        emit(ip)
    }

    func setName(_ ip: UInt32, _ name: String) { hosts[ip]?.name = name; emit(ip) }

    func setNameIfMissing(_ ip: UInt32, _ name: String) {
        guard hosts[ip] != nil, hosts[ip]?.name == nil else { return }
        setName(ip, name)
    }

    func addPort(_ ip: UInt32, _ p: OpenPort) {
        hosts[ip]?.ports.append(p)
        hosts[ip]?.ports.sort { ($0.port, $0.transport.rawValue) < ($1.port, $1.transport.rawValue) }
        emit(ip)
    }

    private func emit(_ ip: UInt32) { if let h = hosts[ip] { cont.yield(.host(h)) } }
}
