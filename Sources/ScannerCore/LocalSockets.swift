import Foundation

/// 本機的一個網路 socket（來自 lsof）
public struct LocalSocket: Identifiable, Hashable, Sendable {
    public let pid: Int32
    public let command: String
    public let fd: String
    public let family: String   // IPv4 / IPv6
    public let proto: String    // TCP / UDP
    public let local: String
    public let remote: String?
    public let state: String?   // TCP 狀態，如 LISTEN、ESTABLISHED

    public var id: String { "\(pid)/\(fd)" }
    public var isListening: Bool { state == "LISTEN" || (proto == "UDP" && remote == nil && localPort > 0) }   // UDP `*:*` 尚未綁定 port，不算監聽
    public var localPort: Int { Int(local.split(separator: ":").last ?? "") ?? 0 }
}

extension NetScan {
    /// 只看得到目前使用者的程式；root 的系統服務需要 sudo
    public static func localSockets() async -> [LocalSocket] {
        parseLsof(await run("/usr/sbin/lsof", ["+c0", "-nP", "-i", "-F", "pcftPnT"]))
    }

    /// 解析 `lsof -F pcftPnT`：每行開頭一個欄位字母，p/c 屬於程序，f 開始一個新的檔案
    public static func parseLsof(_ text: String) -> [LocalSocket] {
        struct Partial { var fd = "", family = "", proto = "", name = "", state: String? }
        var out: [LocalSocket] = []
        var pid: Int32 = 0
        var command = ""
        var cur: Partial?

        func flush() {
            defer { cur = nil }
            guard let c = cur, !c.name.isEmpty else { return }
            let ends = c.name.components(separatedBy: "->")
            out.append(LocalSocket(pid: pid, command: command, fd: c.fd, family: c.family, proto: c.proto,
                                   local: ends[0], remote: ends.count > 1 ? ends[1] : nil, state: c.state))
        }

        for line in text.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let v = String(line.dropFirst())
            switch tag {
            case "p": flush(); pid = Int32(v) ?? 0
            case "c": command = v
            case "f": flush(); cur = Partial(fd: v)
            case "t": cur?.family = v
            case "P": cur?.proto = v
            case "n": cur?.name = v
            case "T" where v.hasPrefix("ST="): cur?.state = String(v.dropFirst(3))
            default: break
            }
        }
        flush()
        return out
    }
}

public enum KillError: LocalizedError, Equatable {
    case protected, notFound, notPermitted, other(Int32)

    public var errorDescription: String? {
        switch self {
        case .protected: String(localized: "不能結束系統程式或 NetScanner 本身")
        case .notFound: String(localized: "程式已經結束了")
        case .notPermitted: String(localized: "沒有權限結束這個程式（可能屬於其他使用者或系統）")
        case .other(let code): String(localized: "無法結束程式（錯誤碼 \(code)）")
        }
    }
}

extension NetScan {
    /// 結束指定 PID（只針對這一個程序，不像 pkill 會用名稱一次殺掉同名的全部程式）。
    /// force = false 送 SIGTERM 讓程式自行收尾；true 送 SIGKILL 立即終止。
    public static func terminate(pid: Int32, force: Bool) throws {
        guard pid > 1, pid != getpid() else { throw KillError.protected }
        guard kill(pid, force ? SIGKILL : SIGTERM) == 0 else {
            switch errno {
            case ESRCH: throw KillError.notFound
            case EPERM: throw KillError.notPermitted
            default: throw KillError.other(errno)
            }
        }
    }
}
