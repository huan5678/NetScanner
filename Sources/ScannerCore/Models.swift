import Foundation

public enum Transport: String, Hashable, Sendable, Codable { case tcp, udp }

public struct OpenPort: Identifiable, Hashable, Sendable, Codable {
    public let port: UInt16
    public let transport: Transport
    public let service: String
    public let banner: String?
    public var id: String { "\(transport.rawValue)/\(port)" }

    public init(port: UInt16, transport: Transport = .tcp, service: String, banner: String?) {
        self.port = port
        self.transport = transport
        self.service = service
        self.banner = banner
    }

    /// 舊版存的「我的最愛」沒有 transport 欄位，當作 TCP
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        port = try c.decode(UInt16.self, forKey: .port)
        transport = try c.decodeIfPresent(Transport.self, forKey: .transport) ?? .tcp
        service = try c.decode(String.self, forKey: .service)
        banner = try c.decodeIfPresent(String.self, forKey: .banner)
    }
}

public struct ScanHost: Identifiable, Hashable, Sendable, Codable {
    public let ipValue: UInt32
    public var name: String?
    public var mac: String?
    public var vendor: String?
    public var ports: [OpenPort] = []

    public var ip: String { IPv4.string(ipValue) }
    public var id: UInt32 { ipValue }

    /// 我的最愛的 key：有 MAC 用 MAC（DHCP 換 IP 也對得上），沒有才退回 IP
    public var favoriteKey: String { mac ?? "ip:\(ip)" }
}

extension ScanHost {
    /// 只知道 IP 的主機（例如手動輸入）；放在 extension 裡才保留編譯器產生的完整初始化方法
    public init(ipValue: UInt32) { self.init(ipValue: ipValue, name: nil, mac: nil, vendor: nil, ports: []) }
}

public enum ScanEvent: Sendable {
    case host(ScanHost)                 // 新增或更新（同 ipValue 覆蓋）
    case progress(Double, String)   // 0...1, 目前階段
    /// ARP 表整個是空的：區域網路上至少會有路由器，空的通常代表 App 沒有「區域網路」權限，讀不到 MAC
    case arpUnavailable
}

public enum ProbeResult: Sendable, Equatable {
    case open(String?)   // 連上，附 banner
    case refused         // RST：port 關閉但主機存在
    case timeout         // 無回應／不可達
}

public enum ScanError: LocalizedError {
    case badRange(String), badPorts(String), tooMany(Int)

    public var errorDescription: String? {
        switch self {
        case .badRange(let s): String(localized: "無法解析網段：\(s)")
        case .badPorts(let s): String(localized: "無法解析 port：\(s)")
        case .tooMany(let n): String(localized: "位址太多（上限 \(n) 個）")
        }
    }
}

public enum IPv4 {
    public static func parse<S: StringProtocol>(_ s: S) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard let n = UInt8(p) else { return nil }
            v = v << 8 | UInt32(n)
        }
        return v
    }

    public static func string(_ v: UInt32) -> String {
        "\(v >> 24).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)"
    }
}

/// IEEE OUI 對照表（Resources/oui.txt，由 fetch-oui.sh 下載後打包進 .app）
public final class VendorDB: Sendable {
    let map: [String: String]

    public init(text: String) {
        var m: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.contains("(hex)") {
            let c = line.components(separatedBy: "(hex)")
            let key = c[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: "")
            m[key] = c[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        map = m
    }

    public static let shared = VendorDB(text: Bundle.main.url(forResource: "oui", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")

    public func lookup(_ mac: String) -> String? {
        let hex = mac.replacingOccurrences(of: ":", with: "")
        guard hex.count == 12, let first = UInt8(hex.prefix(2), radix: 16) else { return nil }
        if first & 0x02 != 0 { return String(localized: "隨機 MAC（私有位址）") }
        return map[String(hex.prefix(6))]
    }
}

/// 看過的裝置：記住每台主機的 MAC 與 IP key，掃描後找出第一次出現的主機
public struct KnownDevices: Sendable, Equatable {
    public private(set) var keys: Set<String>

    public init(keys: Set<String> = []) { self.keys = keys }

    /// 記下這批主機，回傳以前沒看過的 `favoriteKey`。
    /// MAC 或 IP 任一個看過就算認得：讀不到 ARP 時只有 IP，之後拿到 MAC 不該被當成新裝置。
    /// 清單原本是空的（第一次掃描）就全部當作已知，不然第一次會整片都是「新」。
    public mutating func record(_ hosts: [ScanHost]) -> Set<String> {
        let first = keys.isEmpty
        var fresh: Set<String> = []
        for h in hosts {
            let ids = [h.mac, "ip:\(h.ip)"].compactMap { $0 }
            if !first, !ids.contains(where: keys.contains) { fresh.insert(h.favoriteKey) }
            keys.formUnion(ids)
        }
        return fresh
    }
}
