import Foundation
import Testing
@testable import ScannerCore

private func v4(_ n: Int) -> UInt32 { IPv4.parse("192.0.2.\(n)")! }
private func audit(_ t: Double, _ last: Int, cancelled: Bool = false, partial: Bool = false,
                   ports: [UInt16] = [], site: String = "A", duplicate: Bool = false) -> ScanSnapshot {
    var host = ScanHost(ipValue: v4(10))
    host.mac = String(format: "00:11:22:33:44:%02X", last)
    var hosts = [SnapshotHost(host)]
    if duplicate { host.mac = "00:11:22:33:44:FA"; hosts.append(SnapshotHost(host)) }
    return ScanSnapshot(siteID: site,time: Date(timeIntervalSince1970: t),
                        targets: (1...(partial ? 12 : 254)).map(v4),ports: ports,observed: hosts,cancelled: cancelled)
}

@Test func subnetEdgesWithoutExpansion() throws {
    let normal = try #require(IPv4Subnet("192.0.2.42/24"))
    #expect(normal.total == 256 && normal.capacity == 254 && normal.cidr == "192.0.2.0/24")
    #expect(IPv4Subnet("192.0.2.1/255.255.255.0") == normal)
    #expect(IPv4Subnet("192.0.2.1/255.0.255.0") == nil)
    #expect(IPv4Subnet("192.0.2.3/31")?.hosts == v4(2)...v4(3))
    #expect(IPv4Subnet("192.0.2.255/32")?.capacity == 1)
    let all = try #require(IPv4Subnet("0.0.0.0/0"))
    #expect(all.total == 4294967296 && all.capacity == 4294967294)
    #expect(all.page(all.pages-1).last == UInt32.max && all.page(0).count == 256)
    #expect(all.page(Int.max).isEmpty)
}

@Test func ipamPreservesCompleteBaselineAndOverlappingEvidence() throws {
    let subnet = try #require(IPv4Subnet("192.0.2.0/24"))
    var plan = AddressPlan()
    plan.ranges = [try #require(.init(first: "192.0.2.20",last: "192.0.2.29",dhcp: true,purpose: "QA"))]
    let planned = [ExpectedAsset(number: "A", address: DeviceAddress("192.0.2.25")!, mac: nil)]
    let old = audit(100,1), replacement = audit(200,2)
    let snapshots = [old,replacement,audit(300,3,cancelled: true),audit(400,4,partial: true),
                     audit(500,5,ports: [80]),audit(600,6,site: "B")]
    let inventory = IPInventory(subnet: subnet, plan: plan, siteID: "A", snapshots: snapshots, expected: planned,
                                now: Date(timeIntervalSince1970: 700))
    #expect(inventory.baseline?.id == replacement.id && inventory.excluded == 3)
    #expect(inventory.observed.count == 1 && inventory.configured == 10)
    #expect(inventory.state(v4(10)) == .observed && inventory.state(v4(11)) == .unknown)
    #expect(inventory.state(v4(20)) == .reserved && inventory.state(v4(255)) == .special)
    let stale = IPInventory(subnet: subnet, plan: plan, siteID: "A", snapshots: snapshots, expected: [], now: Date(timeIntervalSince1970: 9_000_000))
    #expect(stale.stale && stale.state(v4(10)) == .historical)
    let conflict = IPInventory(subnet: subnet, plan: plan, siteID: "A", snapshots: [audit(600,1,duplicate: true)], expected: [])
    #expect(conflict.state(v4(10)) == .conflict && conflict.history[v4(10)]?.count == 2)
}

@Test func ipamPreviewRejectsOverlapWithoutMutation() throws {
    let site = Site(id:"A",name:"Plant")
    let subnet = try #require(IPv4Subnet("192.0.2.0/24"))
    var plan = AddressPlan()
    let a = try #require(AddressReservation(first:"192.0.2.10",last:"192.0.2.80",dhcp:true,purpose:"=QA, \"Line\""))
    plan.ranges = [a]
    let csv = SiteCSV.encode(plan.export(site: site,subnet: subnet))
    let rows = try AddressPlan.review(csv, site:site, subnet:subnet)
    #expect(rows.first?.item?.purpose == a.purpose && rows.first?.problem == nil)
    let more = csv + "A,192.0.2.0/24,192.0.2.11,192.0.2.12,reserved,X\nA,192.0.3.0/24,192.0.3.1,192.0.3.2,DHCP,X\nB,192.0.2.0/24,192.0.2.90,192.0.2.91,DHCP,Y"
    let conflicts = try AddressPlan.review(more,site:site,subnet:subnet)
    #expect(conflicts.count == 4 && conflicts.allSatisfy { $0.problem != nil })
    #expect(plan.ranges == [a])
    plan.ranges.append(a)
    #expect(throws: Error.self) { try plan.validate(subnet) }
}
