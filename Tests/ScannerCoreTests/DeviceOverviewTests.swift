import Foundation
import Testing
@testable import ScannerCore

@Test func deviceContextWithholdsReassignedIPAndOtherSites() throws {
    var ledger = AssetLedger(siteID: "A")
    let ip = DeviceAddress("192.0.2.4")!
    var host = ScanHost(ipValue: IPv4.parse(ip.description)!)
    let now = Date()
    host.mac = "00:22:33:44:55:66"
    try ledger.ingest([AssetEvidence(source: .snapshot,sourceID: "A1",address: ip,mac: host.mac,observed: now)],siteID:"A")
    let id = try #require(ledger.assets.first?.id)
    #expect(DeviceContext(id:id,ledger:ledger,siteID:"B") == nil)
    let original = try #require(DeviceContext(id:id,ledger:ledger,siteID:"A"))
    #expect(original.since(host) == now)
    host.mac = "00:22:33:44:55:77"
    #expect(original.since(host) == nil)
    try ledger.ingest([AssetEvidence(source:.snapshot,sourceID:"A2",address:ip,mac:host.mac,observed:now)],siteID:"A")
    for asset in ledger.assets {
        let result = try #require(DeviceContext(id:asset.id,ledger:ledger,siteID:"A"))
        #expect(result.addresses.isEmpty)
    }
}

@Test func inspectionJoinUsesIDsNotTextOrIP() throws {
    var ledger = AssetLedger(siteID:"A")
    var p = InspectionProject(siteID:"A",name:"QA",client:"A")
    let d = InspectionDevice(name:"PLC",ip:"192.0.2.21",checks:[.label],rule:InspectionRule())
    p.devices = [d]
    let ref = p.id.uuidString + "/" + d.id.uuidString
    let address = DeviceAddress(d.ip)!
    try ledger.ingest([AssetEvidence(source:.inspection,sourceID:ref,address:address,observed:Date())],siteID:"A")
    let id = try #require(ledger.assets.first?.id)
    let context = try #require(DeviceContext(id:id,ledger:ledger,siteID:"A"))
    #expect(context.devices(in:p) == [d])
    var copy = InspectionProject(siteID:"A",name:"QA",client:"A")
    copy.devices = [d]
    #expect(context.devices(in:copy).isEmpty)
    #expect(context.addresses.isEmpty)
}

@Test func overviewRejectsFutureStaleSimulatedAndNonfiniteReadings() {
    let now = Date()
    func point(_ quality: FieldMeasurement.Quality,_ v: Double? = 1) -> FieldMeasurement {
        FieldMeasurement(source:"x",time:now,value:v,unit:"ms",conditions:"",quality:quality,interval:2)
    }
    #expect(point(.measured).usable(at:now))
    #expect(point(.measured).status(at:now.addingTimeInterval(6)) == .expired)
    #expect(point(.measured).status(at:now.addingTimeInterval(-1)) == .missing)
    #expect(!point(.measured,.infinity).usable(at:now))
    #expect(!point(.measured,nil).usable(at:now))
    for q in [FieldMeasurement.Quality.missing,.unmonitored,.offline,.expired,.simulated] {
        #expect(!point(q).usable(at:now))
    }
}

@Test func recentPingSpansIntervalsAndKeepsMissingSamples() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    var history = QualityHistory()
    for i in 0..<6 {
        let sample = PingSample(t:now.addingTimeInterval(Double(i)),rtt:i == 4 ? nil : Double(i))
        history.record(1,sample:sample,state:i == 4 ? .down : .ok,interval:i < 5 ? 1 : 2)
    }
    let readings = history.recent(1,since:now,limit:3)
    #expect(readings.map(\.rtt) == [3,nil,5])
    #expect(readings.map(\.interval) == [1,1,2])
    #expect(history.recent(1,since:now.addingTimeInterval(5)).count == 1)
    #expect(history.recent(2,since:now).isEmpty)
}
