import Foundation
import Testing
@testable import ScannerCore

@Test func trafficBuildsInterfacesFromColumns() {
    func vb(_ col: OID, _ i: UInt32, _ v: SNMPValue) -> SNMPVarBind { SNMPVarBind(oid: col.appending(i), value: v) }
    let rows = [
        vb(Traffic.ifDescr, 1, .octets(Array("GigabitEthernet1/0/1".utf8))),
        vb(Traffic.ifDescr, 2, .octets(Array("Vlan1".utf8))),
        vb(Traffic.ifSpeed, 1, .gauge32(1_000_000_000)),
        vb(Traffic.ifSpeed, 2, .gauge32(UInt32.max)),
        vb(Traffic.ifOperStatus, 1, .integer(1)),
        vb(Traffic.ifOperStatus, 2, .integer(2)),
        vb(Traffic.ifName, 1, .octets(Array("Gi1/0/1".utf8))),
        vb(Traffic.ifHighSpeed, 2, .gauge32(10_000)),
        vb(Traffic.ifAlias, 1, .octets(Array("AP-3F-01".utf8))),
    ]
    #expect(Traffic.interfaces(rows) == [
        NetInterface(index: 1, name: "Gi1/0/1", alias: "AP-3F-01", up: true, speedMbps: 1000),
        NetInterface(index: 2, name: "Vlan1", alias: "", up: false, speedMbps: 10_000),   // ifSpeed 爆表時用 ifHighSpeed
    ])
}

@Test func trafficRatesHandleWrapAndReset() {
    #expect(Traffic.rate(1_000, 126_000, seconds: 5, wide: true) == 200_000)            // 125,000 B × 8 / 5 s
    #expect(Traffic.rate(UInt64(UInt32.max) - 99, 100, seconds: 1, wide: false) == 1_600) // 32 位元繞回：200 B
    #expect(Traffic.rate(500, 100, seconds: 1, wide: true) == nil)                      // 64 位元變小 = 重設
    #expect(Traffic.rate(1, 2, seconds: 0, wide: true) == nil)

    #expect(Traffic.format(950) == "950 bps")
    #expect(Traffic.format(420_000_000) == "420 Mbps")
    #expect(Traffic.format(2_830_000_000) == "2.83 Gbps")
    #expect(Traffic.format(12_300) == "12.3 kbps")
    #expect(Traffic.format(8_000_000, bytes: true) == "1.00 MB/s")
}

@Test func trafficHistoryRecordsRatesAndPeaks() {
    var h = TrafficHistory()
    let t0 = Date(timeIntervalSince1970: 1_000)
    h.record(.init(t: t0, counters: [1: .init(0, 0)], wide: true))
    #expect(h.points.isEmpty)                                          // 第一次只是基準
    h.record(.init(t: t0.addingTimeInterval(5), counters: [1: .init(625_000, 125_000), 2: .init(9, 9)], wide: true))
    h.record(nil)
    h.record(.init(t: t0.addingTimeInterval(10), counters: [1: .init(1_875_000, 250_000)], wide: true))
    #expect(h.reads == 4 && h.failures == 1)
    #expect(h.series(1, since: t0).map(\.inBps) == [1_000_000, 2_000_000])
    #expect(h.latest(1)?.outBps == 200_000)
    #expect(h.peak(1, since: t0) == 2_000_000)
    #expect(h.points[2] == nil)                                        // 上一次沒讀到的介面不算

    // 超過一小時的點會被丟掉
    var counter: UInt64 = 1_875_000
    for k in 1...800 {
        counter += 1_000
        h.record(.init(t: t0.addingTimeInterval(10 + Double(k) * 5), counters: [1: .init(counter, 0)], wide: true))
    }
    let first = h.points[1]!.first!.t, last = h.points[1]!.last!.t
    #expect(last.timeIntervalSince(first) <= TrafficHistory.keep)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/sbin/snmpd")))
func trafficAgainstRealAgent() throws {
    let agent = try #require(TestAgent(), "snmpd 沒有啟動成功")
    let c = try SNMPClient(host: agent.lo, credentials: agent.creds { $0.version = .v2c })
    let ifs = try Traffic.loadInterfaces(c)
    let lo0 = try #require(ifs.first { $0.name == "lo0" }, "介面清單裡沒有 lo0：\(ifs.map(\.name))")
    #expect(lo0.up)
    let wide = Traffic.supportsWide(c, version: .v2c, index: lo0.index)
    let first = try Traffic.readCounters(c, indexes: ifs.map(\.index), wide: wide)
    #expect(first[lo0.index] != nil)
    // v1 沒有 64 位元計數器，改讀 32 位元的
    let v1 = try SNMPClient(host: agent.lo, credentials: agent.creds { $0.version = .v1 })
    #expect(!Traffic.supportsWide(v1, version: .v1, index: lo0.index))
    #expect(try Traffic.readCounters(v1, indexes: [lo0.index], wide: false)[lo0.index] != nil)
}
