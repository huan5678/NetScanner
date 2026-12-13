import Foundation
import Testing
@testable import ScannerCore

private func record(_ ip: UInt32, _ mac: Int?, _ name: String = "PLC") -> SnapshotHost {
    var host = ScanHost(ipValue: ip)
    host.mac = mac.map { String(format: "02:AA:10:00:00:%02d", $0) }
    host.name = name
    return SnapshotHost(host)
}

private func snap(_ hosts: [SnapshotHost], site: String = "A", time: Double = 10,
                  targets: [UInt32] = [1, 2, 3, 4, 5], ports: [UInt16] = [443],
                  favorites: Bool = false, cancelled: Bool = false, arp: Bool = false) -> ScanSnapshot {
    ScanSnapshot(siteID: site, name: "Sample", time: Date(timeIntervalSince1970: time), targets: targets,
                 ports: ports, observed: hosts, favoritesOnly: favorites, cancelled: cancelled, arpUnavailable: arp)
}

@Test func snapshotPairsDevicesBeforeAddresses() throws {
    let a = snap([record(1, 1), record(2, 2), record(3, 3), record(4, 4, "old")])
    let b = snap([record(1, 2), record(2, 1), record(4, 4, "new"), record(5, 5)])
    let diff = try a.differences(to: b)
    #expect(diff.map(\.kind) == [.moved, .moved, .changed, .missing, .added])
    #expect(diff.first?.after?.ip == "0.0.0.2")
    #expect(diff.filter { $0.matches("old", kind: .changed) }.map(\.csv).count == 1)
    #expect(diff.filter { $0.matches("new", kind: .moved) }.isEmpty)
    #expect(try a.differences(to: a).isEmpty)
    #expect(throws: SnapshotError.self) { try a.differences(to: snap([], site: "B")) }
}

@Test func snapshotAmbiguitiesStayUnresolved() throws {
    let a = snap([record(1, 1)])
    for b in [snap([record(1, 2)]), snap([record(1, nil)]), snap([record(1, 1), record(1, 2)]),
              snap([record(1, 1), record(2, 1)]), snap([record(2, 2)], cancelled: true),
              snap([record(2, 2)], favorites: true), snap([], arp: true),
              snap([], targets: [2, 3]), snap([], ports: [80])] {
        let forward = try a.differences(to: b)
        let reverse = try b.differences(to: a)
        #expect(!forward.isEmpty && !reverse.isEmpty)
        #expect((forward + reverse).allSatisfy { $0.kind == .uncertain })
    }
    let swap = try #require(a.differences(to: snap([record(1, 2)])).first)
    #expect(swap.before?.mac != swap.after?.mac)
    #expect(swap.before?.ip == swap.after?.ip)
}

@Test func snapshotHistoryAndStorage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = SnapshotArchive(siteID: "A", base: root)
    let device = record(1, 1)
    var first = snap([device])
    first.name = "施工前"
    let second = snap([record(2, 1), record(1, 2)], time: 20)
    try await archive.save(second)
    try await archive.save(first)
    let reloaded = try await SnapshotArchive(siteID: "A", base: root).load()
    #expect(reloaded.map(\.id) == [first.id, second.id])
    #expect(reloaded.first?.name == "施工前")
    #expect(try reloaded[0].differences(to: reloaded[1]).map(\.csv) == first.differences(to: second).map(\.csv))
    let all = reloaded + [snap([device], site: "B", time: 30)]
    #expect(first.history(of: device, byIP: false, in: all).map(\.host.ip) == ["0.0.0.1", "0.0.0.2"])
    #expect(first.history(of: device, byIP: true, in: all).map(\.host.mac) == [device.mac, record(1, 2).mac])
    #expect(try await SnapshotArchive(siteID: "B", base: root).load().isEmpty)
    await #expect(throws: SnapshotError.self) { try await archive.save(snap([], site: "B")) }
    first.name = "   "
    await #expect(throws: SnapshotError.self) { try await archive.save(first) }
}

@Test func snapshotCapturesOnlyInventoryFields() throws {
    var host = ScanHost(ipValue: 1)
    host.name = "=untrusted"
    host.mac = "00:11:22:33:44:55"
    host.ports = [OpenPort(port: 443, service: "HTTPS", banner: "PRIVATE")]
    let snapshot = snap([SnapshotHost(host, alias: "原始別名")])
    host.name = "later"
    let csv = try #require(snap([]).differences(to: snapshot).first?.csv)
    #expect(csv.count == 13)
    #expect(csv.contains("'=untrusted") && csv.contains("原始別名"))
    #expect(!csv.joined().contains("PRIVATE"))
    let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    #expect(!json.contains("PRIVATE") && !json.contains("later"))
}

@Test func snapshotCoverageAndReusedIP() throws {
    let stopped = snap([record(2, 2)], cancelled: true)
    #expect(stopped.targets == [2])
    #expect(stopped.addressRanges == "0.0.0.2")
    #expect(snap([], targets: [3, 1, 2, 7]).addressRanges == "0.0.0.1–0.0.0.3, 0.0.0.7")
    let a = snap([record(1, 1)])
    let b = snap([record(2, 1), record(1, 3)])
    #expect(try a.differences(to: b).map(\.kind) == [.moved, .uncertain])
    #expect(try b.differences(to: a).map(\.kind) == [.moved, .uncertain])
}
