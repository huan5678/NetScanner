import Foundation

/// Wake-on-LAN：magic packet 是 6 個 0xFF 加上 16 次 MAC，用 UDP 廣播送到 port 9。
/// 只叫得醒同一個區網（廣播到得了）而且開了 WoL 的設備；送出後無法知道對方有沒有醒，要另外 ping。
public enum WakeOnLAN {
    public enum WakeError: LocalizedError, Equatable {
        case badMAC(String)
        case sendFailed(String)

        public var errorDescription: String? {
            switch self {
            case .badMAC(let s): String(localized: "看不懂 MAC 位址「\(s)」，例如 AA:BB:CC:DD:EE:FF")
            case .sendFailed(let s): String(localized: "喚醒封包送不出去：\(s)")
            }
        }
    }

    /// 接受 `:` 或 `-` 分隔的 MAC
    public static func packet(mac: String) throws -> [UInt8] {
        guard let norm = NetScan.normalizeMAC(mac.replacingOccurrences(of: "-", with: ":")) else { throw WakeError.badMAC(mac) }
        let bytes = norm.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in bytes }
    }

    /// 送到 255.255.255.255 和每個本機區網的廣播位址；macOS 的 255.255.255.255 只走預設介面，所以兩種都送
    public static func send(mac: String) throws {
        try DeviceGate.shared.check(true, ticket: DeviceGate.shared.ticket)
        let pkt = try packet(mac: mac)
        let targets = [UInt32.max] + NetScan.onLinkNetworks().map { $0.net | ~$0.mask }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw WakeError.sendFailed(String(cString: strerror(errno))) }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var sent = 0
        var lastError = ""
        for ip in Set(targets) {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(9).bigEndian
            addr.sin_addr = in_addr(s_addr: ip.bigEndian)
            let n = pkt.withUnsafeBytes { raw in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if n == pkt.count { sent += 1 } else { lastError = String(cString: strerror(errno)) }
        }
        if sent == 0 { throw WakeError.sendFailed(lastError) }
    }
}
