import Foundation
import Testing
@testable import ScannerCore

@Test func parsesServiceOrder() {
    let text = """
    An asterisk (*) denotes that a network service is disabled.
    (1) USB 10/100/1000 LAN
    (Hardware Port: USB 10/100/1000 LAN, Device: en7)

    (*) Thunderbolt Bridge
    (Hardware Port: Thunderbolt Bridge, Device: bridge0)

    (2) Wi-Fi
    (Hardware Port: Wi-Fi, Device: en0)

    (3) My VPN
    (Hardware Port: com.example.vpn, Device: )
    """
    let s = Routes.parseServiceOrder(text)
    #expect(s.map(\.name) == ["USB 10/100/1000 LAN", "Thunderbolt Bridge", "Wi-Fi", "My VPN"])
    #expect(s.map(\.enabled) == [true, false, true, true])
    #expect(s.map(\.device) == ["en7", "bridge0", "en0", nil])
}

@Test func parsesInfoAndStaticRoutes() {
    let info = """
    Manual Configuration
    IP address: 10.10.1.50
    Subnet mask: 255.255.255.0
    Router: (null)
    IPv6 IP address: none
    """
    #expect(Routes.parseInfo(info) == ServiceConfig(manual: true, ip: "10.10.1.50", mask: "255.255.255.0", router: ""))
    #expect(Routes.parseInfo("DHCP Configuration\nIP address: 192.168.1.112\nRouter: 192.168.1.1").router == "192.168.1.1")

    #expect(Routes.parseStaticRoutes("There are no additional IPv4 routes on Wi-Fi.").isEmpty)
    #expect(Routes.parseStaticRoutes("10.0.0.0 255.0.0.0 10.10.1.1\n172.16.0.0\t255.240.0.0\t10.10.1.1\n")
        == [StaticRoute(destination: "10.0.0.0", mask: "255.0.0.0", gateway: "10.10.1.1"),
            StaticRoute(destination: "172.16.0.0", mask: "255.240.0.0", gateway: "10.10.1.1")])
}

@Test func parsesNetstat() {
    let text = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.168.1.1        UGScg                 en7
    192.168.1          link#13            UCS                   en7      !
    192.168.1.1        30:4f:75:fb:2b:28  UHLWIir               en7    818
    """
    let t = Routes.parseNetstat(text)
    #expect(t.map(\.destination) == ["default", "192.168.1"])
    #expect(t[0].gateway == "192.168.1.1" && t[0].netif == "en7")
}

@Test func validatesCommands() throws {
    #expect(try Routes.configCommand(service: "Wi-Fi", ServiceConfig(manual: false)) == ["/usr/sbin/networksetup", "-setdhcp", "Wi-Fi"])
    #expect(try Routes.configCommand(service: "LAN", ServiceConfig(manual: true, ip: "10.0.0.5", mask: "255.255.255.0", router: "10.0.0.1")).suffix(4)
        == ["LAN", "10.0.0.5", "255.255.255.0", "10.0.0.1"])
    #expect(throws: RouteError.self) { try Routes.configCommand(service: "LAN", ServiceConfig(manual: true, ip: "10.0.0.5", mask: "255.0.255.0", router: "10.0.0.1")) }
    #expect(throws: RouteError.self) { try Routes.configCommand(service: "LAN", ServiceConfig(manual: true, ip: "10.0.0.5; rm -rf /", mask: "255.255.255.0", router: "10.0.0.1")) }

    #expect(try Routes.routesCommand(service: "LAN", []) == ["/usr/sbin/networksetup", "-setadditionalroutes", "LAN"])
    #expect(try Routes.routesCommand(service: "LAN", [StaticRoute(destination: "10.0.0.0", mask: "255.0.0.0", gateway: "10.10.1.1")]).suffix(3)
        == ["10.0.0.0", "255.0.0.0", "10.10.1.1"])
    #expect(throws: RouteError.self) { try Routes.routesCommand(service: "LAN", [StaticRoute(destination: "10.1.2.3", mask: "255.0.0.0", gateway: "10.10.1.1")]) }

    #expect(Routes.isMask(0) && Routes.isMask(0xFFFF_FF00) && Routes.isMask(0xFFFF_FFFF))
    #expect(!Routes.isMask(0xFF00_FF00) && !Routes.isMask(0x00FF_FFFF))
}

/// 引號、空白、`$`、反斜線要原封不動傳到指令（不用管理員權限，以 echo 驗證整條 osascript → sh 路徑）
@Test func quotesArgumentsThroughAppleScript() async throws {
    let weird = #"it's "Wi-Fi" $HOME `id` \n ; done"#
    let out = try await Routes.execute([["/bin/echo", weird], ["/bin/echo", "ok"]], admin: false)
    #expect(out.split(separator: "\r").map(String.init) == [weird, "ok"] || out.split(separator: "\n").map(String.init) == [weird, "ok"])
    await #expect(throws: RouteError.self) { try await Routes.execute([["/usr/bin/false"], ["/bin/echo", "never"]], admin: false) }
}

@Test func profilePlanOnlyChangesWhatDiffers() throws {
    let lan = NetworkService(name: "USB LAN", device: "en7", enabled: true)
    let wifi = NetworkService(name: "Wi-Fi", device: "en0", enabled: true)
    let route = StaticRoute(destination: "10.0.0.0", mask: "255.0.0.0", gateway: "10.10.1.1")
    let office = RouteProfile(
        name: "公司", order: ["Wi-Fi", "USB LAN", "Dock LAN"],
        configs: ["USB LAN": ServiceConfig(manual: true, ip: "10.10.1.50", mask: "255.255.255.0", router: "10.10.1.1"),
                  "Wi-Fi": ServiceConfig(manual: false)],
        routes: ["USB LAN": [route], "Dock LAN": []])

    // 目前：LAN 在前、DHCP、沒有路由；Wi-Fi 是 DHCP（位址不同也算一樣）
    let now: [String: ServiceConfig] = ["USB LAN": ServiceConfig(manual: false, ip: "192.168.1.105"),
                                        "Wi-Fi": ServiceConfig(manual: false, ip: "192.168.0.8")]
    let p = try Routes.plan(office, services: [lan, wifi], configs: now, routes: [:])
    #expect(p.skipped == ["Dock LAN"])
    #expect(p.commands.map { $0[1] } == ["-setmanual", "-setadditionalroutes", "-ordernetworkservices"])
    #expect(p.commands.last!.suffix(2) == ["Wi-Fi", "USB LAN"])

    // 已經套用過：什麼都不用做
    let applied = try Routes.plan(office, services: [wifi, lan], configs: ["USB LAN": office.configs["USB LAN"]!, "Wi-Fi": now["Wi-Fi"]!],
                                  routes: ["USB LAN": [route]])
    #expect(applied.commands.isEmpty)

    // 設定檔裡的錯誤值在產生指令時就擋下
    var bad = office
    bad.configs["USB LAN"]!.mask = "255.0.255.0"
    #expect(throws: RouteError.self) { try Routes.plan(bad, services: [lan, wifi], configs: now, routes: [:]) }

    // 存取格式來回一致
    let data = try JSONEncoder().encode([office])
    #expect(try JSONDecoder().decode([RouteProfile].self, from: data) == [office])
}

@Test func routeTriggersMatchCurrentNetwork() throws {
    let services = [NetworkService(name: "USB LAN", device: "en7", enabled: true),
                    NetworkService(name: "Wi-Fi", device: "en0", enabled: true)]
    let table = [RouteEntry(id: 0, destination: "default", gateway: "10.10.1.1", flags: "UGScg", netif: "en7"),
                 RouteEntry(id: 1, destination: "default", gateway: "192.168.1.1", flags: "UGScIg", netif: "en0")]
    let s = try #require(Routes.state(table: table, services: services))
    #expect(s == NetworkState(service: "USB LAN", device: "en7", gateway: "10.10.1.1"))
    #expect(s.key == "en7|10.10.1.1")

    #expect(try Routes.cidr("10.10.1.7/24") == (0x0A0A_0100, 0xFFFF_FF00))
    #expect(throws: RouteError.self) { try Routes.cidr("10.10.1.0") }
    #expect(throws: RouteError.self) { try Routes.cidr("10.10.1.0/33") }

    #expect(Routes.matches(RouteTrigger(service: "USB LAN", subnet: "10.10.1.0/24"), s))
    #expect(Routes.matches(RouteTrigger(service: nil, subnet: "10.10.0.0/16"), s))      // 任何服務
    #expect(Routes.matches(RouteTrigger(service: "USB LAN"), s))                        // 只看服務
    #expect(!Routes.matches(RouteTrigger(service: "Wi-Fi", subnet: "10.10.1.0/24"), s))
    #expect(!Routes.matches(RouteTrigger(service: nil, subnet: "192.168.1.0/24"), s))
    #expect(!Routes.matches(RouteTrigger(), s))                                          // 沒設條件不算數
    #expect(!Routes.matches(RouteTrigger(service: nil, subnet: "壞掉"), s))

    // 沒有 IPv4 gateway（例如 link#）時，網段條件不成立
    let link = NetworkState(service: "USB LAN", device: "en7", gateway: nil)
    #expect(!Routes.matches(RouteTrigger(service: "USB LAN", subnet: "10.10.1.0/24"), link))

    // 列表前面的先比
    let p = { (n: String, t: RouteTrigger?) in RouteProfile(name: n, order: [], configs: [:], routes: [:], trigger: t) }
    let list = [p("家裡", RouteTrigger(service: "Wi-Fi")), p("公司", RouteTrigger(subnet: "10.10.1.0/24")),
                p("機房", RouteTrigger(subnet: "10.0.0.0/8")), p("舊的", nil)]
    #expect(Routes.match(list, s)?.name == "公司")

    // 舊版存的設定檔（沒有 trigger 欄位）照樣讀得進來
    let old = #"[{"name":"舊","order":["Wi-Fi"],"configs":{},"routes":{}}]"#
    let decoded = try JSONDecoder().decode([RouteProfile].self, from: Data(old.utf8))
    #expect(decoded.first?.trigger == nil)
}
