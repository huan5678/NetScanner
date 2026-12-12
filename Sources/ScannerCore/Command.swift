import Foundation

/// 「所有主機」頁指令列的一行輸入
public enum Command: Equatable, Sendable {
    public enum Tool: String, Sendable { case ports, snmp, modbus, trace, traffic }

    case scan(String?)                 // nil = 用目前的網段
    case ports(String)                 // 空字串 = 恢復常用 port
    case open(ip: String, tool: Tool?) // 打開主機頁，tool 有值就直接執行
    case stop
    case note(String)                  // 編輯清單中的設備資料
    case ping(String)                  // 加進連線品質監測（完整 IP）
    case wake(String)                  // 完整 IP，或已正規化的 MAC（AA:BB:…）
    case filter(String)                // 不是指令的文字：過濾列表

    public enum ParseError: LocalizedError, Equatable {
        case missingTarget(String)
        case badTarget(String)

        public var errorDescription: String? {
            switch self {
            case .missingTarget(let verb): String(localized: "「\(verb)」後面要接主機，例如 \(verb) .10")
            case .badTarget(let t): String(localized: "看不懂「\(t)」，請輸入 IP 或尾碼，例如 192.168.1.10 或 .10")
            }
        }
    }

    /// base：目前的網段文字，用來把 `.10` 這種尾碼補成完整 IP
    public static func parse(_ text: String, base: String) throws -> Command {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return .scan(nil) }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts[0].lowercased()
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        switch verb {
        case "scan": return .scan(rest.isEmpty ? nil : rest)
        case "ports": return .ports(rest)   // 「port .10」是對一台掃 port，「ports 22,80」是設定
        case "stop": return .stop
        case "note":
            // 只有 note 加有效目標才是指令，其他文字仍能用來搜尋。
            if let ip = try? resolve(rest, base: base) { return .note(ip) }
            return .filter(line)
        case "ping":
            guard !rest.isEmpty else { throw ParseError.missingTarget(verb) }
            return .ping(try resolve(rest, base: base))
        case "wake":
            guard !rest.isEmpty else { throw ParseError.missingTarget(verb) }
            if let mac = NetScan.normalizeMAC(rest.replacingOccurrences(of: "-", with: ":")) { return .wake(mac) }
            return .wake(try resolve(rest, base: base))
        case "open", "port", "snmp", "modbus", "trace", "traffic":
            guard !rest.isEmpty else { throw ParseError.missingTarget(verb) }
            let tool: Tool? = switch verb {
            case "port": .ports
            case "snmp": .snmp
            case "modbus": .modbus
            case "trace": .trace
            case "traffic": .traffic
            default: nil
            }
            return .open(ip: try resolve(rest, base: base), tool: tool)
        default:
            // 直接打 IP 或網段就掃描；`.10` 打開主機頁；其他都當過濾
            if line.hasPrefix("."), let ip = try? resolve(line, base: base) { return .open(ip: ip, tool: nil) }
            if (try? NetScan.parseRange(line)) != nil { return .scan(line) }
            return .filter(line)
        }
    }

    /// `.10` → 目前網段前三段 + 10；完整 IP 原樣通過
    static func resolve(_ target: String, base: String) throws -> String {
        if IPv4.parse(target) != nil { return target }
        guard target.hasPrefix("."), let last = UInt8(target.dropFirst()),
              let first = (try? NetScan.parseRange(base))?.first else { throw ParseError.badTarget(target) }
        return IPv4.string(first & 0xFFFF_FF00 | UInt32(last))
    }
}
