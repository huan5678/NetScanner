import Foundation

/// 系統設定 → 網路裡的一個服務（Wi-Fi、USB LAN…），依服務順序排列：
/// 連上的服務中排最前面、且有 router 的那個負責預設路由（對外）
public struct NetworkService: Identifiable, Hashable, Sendable {
    public let name: String
    public let device: String?
    public let enabled: Bool
    public var id: String { name }
}

/// 一個服務的 IPv4 設定（`networksetup -getinfo`）
public struct ServiceConfig: Equatable, Sendable, Codable {
    public var manual: Bool
    public var ip: String
    public var mask: String
    public var router: String
    public init(manual: Bool, ip: String = "", mask: String = "", router: String = "") {
        self.manual = manual; self.ip = ip; self.mask = mask; self.router = router
    }
}

/// 永久靜態路由：目的網段經由某服務的 gateway（`networksetup -setadditionalroutes`）
public struct StaticRoute: Hashable, Sendable, Codable {
    public var destination: String
    public var mask: String
    public var gateway: String
    public init(destination: String, mask: String, gateway: String) {
        self.destination = destination; self.mask = mask; self.gateway = gateway
    }
}

/// 目前生效的路由表一列（`netstat -rn -f inet`）
public struct RouteEntry: Identifiable, Hashable, Sendable {
    public let id: Int
    public let destination: String
    public let gateway: String
    public let flags: String
    public let netif: String
}

public enum RouteError: LocalizedError, Equatable {
    case invalid(String)
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let msg): msg
        case .cancelled: String(localized: "已取消，沒有變更任何設定")
        case .failed(let msg): msg.isEmpty ? String(localized: "套用失敗") : msg
        }
    }
}

public enum Routes {
    static let networksetup = "/usr/sbin/networksetup"

    // MARK: 讀取（不需要管理員權限）

    public static func services() async -> [NetworkService] {
        parseServiceOrder(await NetScan.run(networksetup, ["-listnetworkserviceorder"]))
    }

    public static func config(of service: String) async -> ServiceConfig {
        parseInfo(await NetScan.run(networksetup, ["-getinfo", service]))
    }

    public static func staticRoutes(of service: String) async -> [StaticRoute] {
        parseStaticRoutes(await NetScan.run(networksetup, ["-getadditionalroutes", service]))
    }

    public static func table() async -> [RouteEntry] {
        parseNetstat(await NetScan.run("/usr/sbin/netstat", ["-rn", "-f", "inet"]))
    }

    /// ```
    /// (1) USB 10/100/1000 LAN
    /// (Hardware Port: USB 10/100/1000 LAN, Device: en7)
    /// (*) Thunderbolt Bridge          ← 停用的服務
    /// ```
    public static func parseServiceOrder(_ text: String) -> [NetworkService] {
        var out: [NetworkService] = []
        var pending: (name: String, enabled: Bool)?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("("), let close = line.firstIndex(of: ")") else { continue }
            if line.hasPrefix("(Hardware Port:") {
                guard let p = pending else { continue }
                var device: String?
                if let r = line.range(of: "Device: ") {
                    let d = line[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ") "))
                    device = d.isEmpty ? nil : d
                }
                out.append(NetworkService(name: p.name, device: device, enabled: p.enabled))
                pending = nil
            } else {
                if let p = pending { out.append(NetworkService(name: p.name, device: nil, enabled: p.enabled)) }
                let tag = line[line.index(after: line.startIndex)..<close]
                let name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                pending = name.isEmpty ? nil : (name, tag != "*")
            }
        }
        if let p = pending { out.append(NetworkService(name: p.name, device: nil, enabled: p.enabled)) }
        return out
    }

    /// `Manual Configuration` / `DHCP Configuration`，接著 `IP address:`、`Subnet mask:`、`Router:`
    public static func parseInfo(_ text: String) -> ServiceConfig {
        var c = ServiceConfig(manual: false)
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Manual Configuration") { c.manual = true }
            // 只收合法的 IPv4；`none`、`(null)` 都當作沒有
            func value(_ key: String) -> String? {
                guard line.hasPrefix(key) else { return nil }
                let v = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                return IPv4.parse(v) != nil ? v : ""
            }
            if let v = value("IP address:") { c.ip = v }
            else if let v = value("Subnet mask:") { c.mask = v }
            else if let v = value("Router:") { c.router = v }
        }
        return c
    }

    /// 每一列取前三個 IPv4（目的、遮罩、gateway）；沒有路由時 networksetup 只回一句說明，自然解析成空陣列
    public static func parseStaticRoutes(_ text: String) -> [StaticRoute] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let ips = line.split(whereSeparator: \.isWhitespace).map(String.init).filter { IPv4.parse($0) != nil }
            return ips.count >= 3 ? StaticRoute(destination: ips[0], mask: ips[1], gateway: ips[2]) : nil
        }
    }

    /// 跳過 ARP 快取（flags 含 W 的複製路由），其餘照原樣列出
    public static func parseNetstat(_ text: String) -> [RouteEntry] {
        var out: [RouteEntry] = []
        var inTable = false
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if cols.first == "Destination" { inTable = true; continue }
            guard inTable, cols.count >= 4, !cols[2].contains("W") else { continue }
            out.append(RouteEntry(id: out.count, destination: cols[0], gateway: cols[1], flags: cols[2], netif: cols[3]))
        }
        return out
    }

    // MARK: 寫入指令（要用管理員權限執行）

    public static func orderCommand(_ services: [NetworkService]) -> [String] {
        [networksetup, "-ordernetworkservices"] + services.map(\.name)
    }

    /// 驗證後組出 `-setmanual`／`-setdhcp`；這些值會以 root 執行，所以在這裡把關
    public static func configCommand(service: String, _ c: ServiceConfig) throws -> [String] {
        guard c.manual else { return [networksetup, "-setdhcp", service] }
        try requireIP(c.ip, String(localized: "IP 位址"))
        try requireMask(c.mask)
        // ponytail: 手動設定一定要填 router；不想讓這張網卡對外，就把它排在對外的服務後面
        try requireIP(c.router, String(localized: "Router"))
        return [networksetup, "-setmanual", service, c.ip, c.mask, c.router]
    }

    /// 空陣列＝清除這個服務的所有靜態路由
    public static func routesCommand(service: String, _ routes: [StaticRoute]) throws -> [String] {
        var args = [networksetup, "-setadditionalroutes", service]
        for r in routes {
            try requireIP(r.destination, String(localized: "目的網段"))
            try requireMask(r.mask)
            try requireIP(r.gateway, String(localized: "Gateway"))
            let d = IPv4.parse(r.destination)!, m = IPv4.parse(r.mask)!
            guard d & m == d else {
                throw RouteError.invalid(String(localized: "\(r.destination) 不是 \(r.mask) 的網段起點，應該是 \(IPv4.string(d & m))"))
            }
            args += [r.destination, r.mask, r.gateway]
        }
        return args
    }

    static func requireIP(_ s: String, _ field: String) throws {
        guard IPv4.parse(s) != nil else { throw RouteError.invalid(String(localized: "\(field)「\(s)」不是有效的 IPv4 位址")) }
    }

    static func requireMask(_ s: String) throws {
        guard let m = IPv4.parse(s), isMask(m) else { throw RouteError.invalid(String(localized: "子網路遮罩「\(s)」不正確")) }
    }

    /// 遮罩必須是左邊連續的 1，例如 255.255.255.0
    static func isMask(_ m: UInt32) -> Bool { let inv = ~m; return inv & (inv &+ 1) == 0 }

    // MARK: 執行

    /// 用單引號包住每個參數，內含的單引號改成 `'\''`
    static func shellLine(_ commands: [[String]]) -> String {
        commands.map { $0.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") }
            .joined(separator: " && ")
    }

    static func appleScript(_ commands: [[String]], admin: Bool) -> String {
        let escaped = shellLine(commands).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(escaped)\"" + (admin ? " with administrator privileges" : "")
    }

    /// 一次輸入密碼執行全部指令（macOS 原生的管理員密碼框）；任何一個失敗就停下並丟出錯誤
    @discardableResult
    public static func execute(_ commands: [[String]], admin: Bool = true) async throws -> String {
        let script = appleScript(commands, admin: admin)
        let (status, out, err) = await withCheckedContinuation { (c: CheckedContinuation<(Int32, String, String), Never>) in
            Thread.detachNewThread {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script]
                let o = Pipe(), e = Pipe()
                p.standardOutput = o
                p.standardError = e
                do { try p.run() } catch { return c.resume(returning: (-1, "", error.localizedDescription)) }
                let od = o.fileHandleForReading.readDataToEndOfFile()
                let ed = e.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: (p.terminationStatus, String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self)))
            }
        }
        guard status == 0 else {
            if err.contains("(-128)") { throw RouteError.cancelled }
            // osascript 的錯誤格式：`0:12: execution error: <訊息> (1)`
            let msg = err.components(separatedBy: "execution error: ").last ?? err
            throw RouteError.failed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out.trimmingCharacters(in: .newlines)
    }
}

/// 一組可以一鍵套用的路由設定：服務順序、各服務的 IP 設定與靜態路由（以服務名稱對應）
public struct RouteProfile: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var order: [String]
    public var configs: [String: ServiceConfig]
    public var routes: [String: [StaticRoute]]
    public var trigger: RouteTrigger?   // 舊版存的設定檔沒有這個欄位，讀進來是 nil
    public var id: String { name }
    public init(name: String, order: [String], configs: [String: ServiceConfig], routes: [String: [StaticRoute]],
                trigger: RouteTrigger? = nil) {
        self.name = name; self.order = order; self.configs = configs; self.routes = routes; self.trigger = trigger
    }
}

/// 設定檔的自動套用條件：網路服務（nil = 任何服務）與預設 gateway 所在網段（空字串 = 不看）
public struct RouteTrigger: Codable, Equatable, Sendable {
    public var service: String?
    public var subnet: String
    public init(service: String? = nil, subnet: String = "") { self.service = service; self.subnet = subnet }
    /// 兩個條件都沒設就不算數，免得任何網路都符合
    public var isEmpty: Bool { service == nil && subnet.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// 這台 Mac 目前對外的網路：路由表第一條 default 走的介面、gateway，以及對應的網路服務
public struct NetworkState: Equatable, Sendable {
    public let service: String?
    public let device: String
    public let gateway: String?
    public init(service: String?, device: String, gateway: String?) { self.service = service; self.device = device; self.gateway = gateway }
    /// 用來判斷「同一個網路」：同一張網卡、同一個 gateway
    public var key: String { "\(device)|\(gateway ?? "")" }
}

extension Routes {
    /// 把設定檔套到這台 Mac 目前的狀態：只產生有差異的指令（先 IP、再靜態路由、最後服務順序）。
    /// 設定檔裡有、這台現在沒有的服務（例如 USB 網卡沒插）略過並回報。
    public static func plan(_ p: RouteProfile, services: [NetworkService],
                            configs: [String: ServiceConfig], routes: [String: [StaticRoute]]) throws -> (commands: [[String]], skipped: [String]) {
        let names = services.map(\.name)
        let skipped = Array(Set(p.order).union(p.configs.keys).union(p.routes.keys).subtracting(names)).sorted()
        var cmds: [[String]] = []
        for name in names {
            if let want = p.configs[name], let now = configs[name], !sameSetting(want, now) {
                cmds.append(try configCommand(service: name, want))
            }
            if let want = p.routes[name], Set(want) != Set(routes[name] ?? []) {
                cmds.append(try routesCommand(service: name, want))
            }
        }
        // 設定檔沒提到的服務照目前的相對順序接在後面
        let ordered = p.order.filter(names.contains) + names.filter { !p.order.contains($0) }
        if ordered != names {
            cmds.append(orderCommand(ordered.compactMap { n in services.first { $0.name == n } }))
        }
        return (cmds, skipped)
    }

    /// DHCP 拿到的位址每次可能不同，兩邊都是 DHCP 就算一樣
    static func sameSetting(_ a: ServiceConfig, _ b: ServiceConfig) -> Bool {
        a.manual == b.manual && (!a.manual || (a.ip == b.ip && a.mask == b.mask && a.router == b.router))
    }
}

// MARK: - 自動套用

extension Routes {
    public static func state(table: [RouteEntry], services: [NetworkService]) -> NetworkState? {
        guard let d = table.first(where: { $0.destination == "default" }) else { return nil }
        return NetworkState(service: services.first { $0.device == d.netif }?.name, device: d.netif,
                            gateway: IPv4.parse(d.gateway) != nil ? d.gateway : nil)
    }

    /// "10.10.1.0/24" → (網段, 遮罩)；位址或前綴長度不對就丟錯
    public static func cidr(_ text: String) throws -> (network: UInt32, mask: UInt32) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let ip = IPv4.parse(String(parts[0])), let bits = Int(parts[1]), (0...32).contains(bits) else {
            throw RouteError.invalid(String(localized: "網段格式要像 10.10.1.0/24：\(text)"))
        }
        let mask: UInt32 = bits == 0 ? 0 : UInt32.max << (32 - bits)
        return (ip & mask, mask)
    }

    public static func matches(_ t: RouteTrigger, _ s: NetworkState) -> Bool {
        guard !t.isEmpty else { return false }
        if let svc = t.service, svc != s.service { return false }
        let subnet = t.subnet.trimmingCharacters(in: .whitespaces)
        guard !subnet.isEmpty else { return true }
        guard let (net, mask) = try? cidr(subnet), let gw = s.gateway.flatMap({ IPv4.parse($0) }) else { return false }
        return gw & mask == net
    }

    /// 列表裡第一組符合的設定檔
    public static func match(_ profiles: [RouteProfile], _ s: NetworkState) -> RouteProfile? {
        profiles.first { $0.trigger.map { matches($0, s) } ?? false }
    }
}
