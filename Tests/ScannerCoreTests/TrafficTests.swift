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
    let reading = try Traffic.sample(c, indexes: [lo0.index], wide: wide)
    #expect(reading.uptime != nil)
    #expect(reading.health[lo0.index]?.state == .up)
    #expect(try PanelPort.load(c, interfaces: [lo0]).isEmpty)
    // v1 沒有 64 位元計數器，改讀 32 位元的
    let v1 = try SNMPClient(host: agent.lo, credentials: agent.creds { $0.version = .v1 })
    #expect(try Traffic.sample(v1, indexes: [lo0.index], wide: false).health[lo0.index]?.state == .up)
    #expect(!Traffic.supportsWide(v1, version: .v1, index: lo0.index))
    #expect(try Traffic.readCounters(v1, indexes: [lo0.index], wide: false)[lo0.index] != nil)
}

private func sample(_ t: Int, rx: UInt64 = 100, err: UInt64? = 100, admin: UInt64 = 1, oper: UInt64 = 1,
                    boot: UInt32 = 500, mark: UInt32 = 1, wide: Bool = true) -> Traffic.Reading {
    var h = InterfaceHealth(admin: admin, oper: oper, discontinuity: mark, values: [.outErrors: 0, .inDiscards: 0, .outDiscards: 0])
    h.values[.inErrors] = err
    return .init(t: Date(timeIntervalSince1970: Double(t)), counters: [9: .init(rx, 0)], wide: wide,
                 uptime: boot, health: [9: h])
}

@Test func trafficHealthWindowAndMissingData() {
    var h = TrafficHistory()
    h.record(sample(0))
    #expect(h.health.totals[9] == nil)
    h.record(sample(5, err: 106))
    #expect(h.health.totals[9]?[.inErrors] == 6)
    #expect(h.health.sum(9, .inDiscards, .outDiscards) == 0)
    #expect(h.health.needsAttention(9))
    h.record(sample(300, err: 106))
    #expect(h.health.totals[9]?[.inErrors] == 6)
    h.record(sample(305, err: 106))
    #expect(h.health.totals[9]?[.inErrors] == 0)
    #expect(!h.health.needsAttention(9))
    h.record(sample(310, rx: 300, err: nil))
    #expect(h.health.sum(9, .inErrors, .outErrors) == nil)
    #expect(h.latest(9)?.inBps == 320)
    h.record(nil, at: Date(timeIntervalSince1970: 315))
    #expect(h.health.current[9]?.state == .failed)
    #expect(h.latest(9) == nil)
    #expect(h.health.events.last?.kind == .failed)
}

@Test func trafficHealthResetsRateAndIncrements() {
    for next in [sample(5, rx: 1, err: 1, wide: false), sample(5, rx: 9999, err: 120, boot: 2),
                 sample(5, rx: 1000, err: 140, mark: 5), sample(5, rx: 0, err: 100, wide: false)] {
        var h = TrafficHistory()
        h.record(sample(0, wide: next.wide))
        h.record(next)
        #expect(h.latest(9)?.inBps == nil)
        #expect(h.health.totals[9] == nil)
        #expect(h.health.events.map(\.kind) == [.reset])
        h.record(.init(t: Date(timeIntervalSince1970: 10), counters: next.counters, wide: next.wide,
                       uptime: next.uptime, health: next.health))
        #expect(h.latest(9)?.inBps == 0)
        #expect(h.health.totals[9]?[.inErrors] == 0)
    }
}

@Test func trafficHealthTransitions() {
    var h = TrafficHistory()
    h.record(sample(0))
    h.record(sample(5, oper: 2))
    #expect(h.health.needsAttention(9))
    h.record(sample(10, oper: 2))
    h.record(sample(15))
    #expect(h.health.events.map(\.kind) == [.down, .recovered])
    #expect(h.health.needsAttention(9))
    h.record(sample(20, admin: 2, oper: 2))
    #expect(!h.health.needsAttention(9))
    #expect(h.health.events.map(\.kind) == [.down, .recovered, .disabled])
    h.record(sample(325))
    #expect(h.health.events.isEmpty)
    #expect(InterfaceHealth(admin: nil, oper: 2).state == .unknown)
}

private func port(_ index: UInt32, _ name: String) -> NetInterface {
    NetInterface(index: index, name: name, up: true, speedMbps: 1000)
}

@Test func trafficPanelUsesOnlyReliableLabels() {
    let list = [port(10006, "Gi1/0/2"), port(2, "Gi2/0/2"), port(3, "Gi1/0/3.10"),
                port(4, "Vlan4"), port(5, "Port-channel5"), port(6, "Loopback0"), port(7, "if7"),
                port(8, "Gi1/0/8"), port(9, "GigabitEthernet1/0/8"), port(10, "Port 10"),
                port(11, "eth11"), port(12, "SFP+1")]
    let result = PanelPort.resolve(list, metadata: [
        .init(oid: PanelPort.connector.appending(10), value: .integer(2)),
        .init(oid: PanelPort.ifType.appending(11), value: .integer(135))
    ])
    #expect(result.map(\.index) == [10006, 2, 12])
    #expect(result.first?.number == 2)
    #expect(result.allSatisfy { !$0.mapped })
    #expect(result.last?.optical == true)
}

@Test func trafficPanelUsesPhysicalMappingBeforeName() throws {
    let list = [port(10006, "Gi1/0/40")]
    let metadata: [SNMPVarBind] = [
        .init(oid: PanelPort.mapping.appending(43, 0), value: .oid(PanelPort.ifIndex.appending(10006))),
        .init(oid: PanelPort.entityClass.appending(43), value: .integer(10)),
        .init(oid: PanelPort.entityName.appending(43), value: .octets(Array("Port 2".utf8)))
    ]
    let result = try #require(PanelPort.resolve(list, metadata: metadata).first)
    #expect(result.number == 2 && result.index == 10006 && result.mapped)
    #expect(PanelPort.resolve(list, metadata: Array(metadata.dropLast())).first?.number == 40)
    #expect(PanelPort.resolve([port(2, "Vlan2")]).isEmpty)
}

@Test func trafficPanelCalibrationIsScopedAndStable() throws {
    let suite = "panel.\(UUID())"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    for n in [8, 24, 48] {
        let ports = PanelPort.resolve((1...n).map { port(UInt32(500 + $0), "Gi1/0/\($0)") })
        var layout = PortLayout(count: n)
        #expect(layout.banks(ports).flatMap { $0 }.count == n)
        #expect(layout.banks(ports)[0][1].number == (n == 8 ? 2 : 3))
        layout.across = true
        #expect(layout.banks(ports)[0][1].number == 2)
        layout.exchange(ports[0].id, ports[1].id)
        PortLayout.save(layout, device: "A.mac", defaults: d)
        #expect(PortLayout.load(device: "A.mac", defaults: d)?.banks(ports)[0][0].index == 502)
        #expect(PortLayout.load(device: "B.mac", defaults: d) == nil)
        #expect(layout.banks(Array(ports.dropFirst()))[0][0].index == 502)
        PortLayout.save(nil, device: "A.mac", defaults: d)
        #expect(PortLayout.load(device: "A.mac", defaults: d) == nil)
    }
}

@Test func trafficCancelledPollStopsBeforeReading() async throws {
    let host = try #require(IPv4.parse("127.0.0.1"))
    let client = try SNMPClient(host: host, credentials: SNMPCredentials())
    await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        #expect(throws: CancellationError.self) { try Traffic.loadInterfaces(client) }
        #expect(throws: CancellationError.self) { try PanelPort.load(client, interfaces: []) }
        #expect(throws: CancellationError.self) { try Traffic.sample(client, indexes: [1], wide: true) }
    }.value
}
