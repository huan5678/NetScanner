import Testing
@testable import ScannerCore

@Test func knownDevicesFlagsOnlyFirstSightings() {
    let router = ScanHost(ipValue: IPv4.parse("192.168.1.1")!, name: nil, mac: "aa:aa:aa:aa:aa:01", vendor: nil, ports: [])
    let nas = ScanHost(ipValue: IPv4.parse("192.168.1.20")!, name: nil, mac: "aa:aa:aa:aa:aa:20", vendor: nil, ports: [])
    var known = KnownDevices()

    // 第一次掃描只記錄，不標新
    #expect(known.record([router]).isEmpty)
    // 新的 MAC 才算新裝置
    #expect(known.record([router, nas]) == ["aa:aa:aa:aa:aa:20"])
    #expect(known.record([router, nas]).isEmpty)

    // 只知道 IP 的主機，之後拿到 MAC 不算新
    let printerIPOnly = ScanHost(ipValue: IPv4.parse("192.168.1.30")!)
    #expect(known.record([printerIPOnly]) == ["ip:192.168.1.30"])
    var printer = printerIPOnly
    printer.mac = "aa:aa:aa:aa:aa:30"
    #expect(known.record([printer]).isEmpty)

    // 同一台 DHCP 換了 IP（MAC 相同）不算新
    let routerMoved = ScanHost(ipValue: IPv4.parse("192.168.1.2")!, name: nil, mac: router.mac, vendor: nil, ports: [])
    #expect(known.record([routerMoved]).isEmpty)
}
