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
