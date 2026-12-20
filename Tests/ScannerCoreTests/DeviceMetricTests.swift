import Foundation
import Testing
@testable import ScannerCore

private let scalar = OID("1.3.6.1.4.1.32473.1.1.0")!
private let column = OID("1.3.6.1.2.1.31.1.1.1.6")!
private let identity = OID("1.3.6.1.2.1.31.1.1.1.1")!
private func sample(_ i: Int) -> Date { Date(timeIntervalSince1970: Double(i)) }

@Test func metricRateDiscontinuitiesAndLargeCounters() throws {
    let catalog = MetricCatalog([.init(oid: scalar, value: .counter64(1))])
    var definition = try #require(catalog.definition(scalar, name: "Counter"))
    definition.mode = .rate
    var series = MetricSeries()
    let large: UInt64 = 1 << 56
    for (time,value,up) in [(0,large,10),(5,large+5,15),(10,large+5,20),(15,3,25),(20,9,2),(60,30,42)] {
        series.record(.counter64(value), at: sample(time), definition: definition, interval: 5, uptime: UInt32(up))
    }
    #expect(series.points.map(\.value) == [nil,1,0,nil,nil,nil])
    series.interrupt()
    series.record(.counter64(10000), at: sample(65), definition: definition, interval: 5)
    series.record(nil, at: sample(70), definition: definition, interval: 5)
    series.record(.counter64(50000), at: sample(75), definition: definition, interval: 5)
    #expect(series.points.suffix(3).allSatisfy { $0.value == nil })
    definition.mode = .delta
    series.record(.counter64(50025), at: sample(80), definition: definition, interval: 5)
    #expect(series.points.last?.value == 25)
}

@Test func metricThresholdAndMaintenance() throws {
    let catalog = MetricCatalog([.init(oid:scalar, value:.gauge32(0))])
    var d = try #require(catalog.definition(scalar, name: "Temperature"))
    d.scale = 0.1; d.offset = -2; d.limit = 40
    var s = MetricSeries()
    let values: [UInt32?] = [0,nil,450,451,452,410,450]
    for (i,n) in values.enumerated() {
        s.record(n.map(SNMPValue.gauge32), at: sample(i), definition: d, interval: 1, muted: i == 2)
    }
    #expect(s.points[0].value == -2 && s.points[1].value == nil)
    #expect(s.points.map(\.alert) == [false,false,false,true,false,false,true])
}

@Test func metricTemplateChecksStableIndexAndModel() throws {
    func catalog(_ i: UInt32, model: UInt32 = 1, duplicate: Bool = false) -> MetricCatalog {
        var rows: [SNMPVarBind] = [.init(oid: column.appending(i),value: .counter64(500)),
                                   .init(oid: identity.appending(i),value: .octets(Array("Gi1/1".utf8))),
                                   .init(oid: OID("1.3.6.1.2.1.1.2.0")!,value: .oid(OID([1,3,6,1,4,1,32473,model])))]
        if duplicate { rows.append(.init(oid: identity.appending(i+1),value:.octets(Array("Gi1/1".utf8)))) }
        return MetricCatalog(rows)
    }
    let initial = catalog(2)
    let metric = try #require(initial.definition(column.appending(2), name: "Port 1"))
    let next = catalog(7)
    let binding = try #require(next.resolve(metric))
    #expect(binding.oid == column.appending(7))
    #expect(binding.checked(next.values) == .counter64(500))
    #expect(binding.checked([binding.oid:.counter64(0)]) == nil)
    #expect(catalog(7,duplicate:true).resolve(metric) == nil)
    let t = MetricTemplate(name:"Family",model:initial.model,definitions:[metric])
    #expect(t.verified(in: next, confirmedModel:false)?.count == 1)
    #expect(t.verified(in: catalog(7,model:9),confirmedModel:true) == nil)
    let json = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
    #expect(!json.contains("community") && !json.contains("Password") && !json.contains("credentials"))
    #expect(MetricCatalog([]).definition(scalar,name:"None") == nil)
}

@Test func metricPowerPartialAndStackedPortNumbers() throws {
    let main = OID("1.3.6.1.2.1.105.1.3.1.1")!
    let port = OID("1.3.6.1.2.1.105.1.1.1.6")!
    let catalog = MetricCatalog([.init(oid:main.appending(2,1),value:.gauge32(180)),
                                 .init(oid:main.appending(4,1),value:.gauge32(0)),
                                 .init(oid:port.appending(1,3),value:.integer(3)),
                                 .init(oid:port.appending(2,3),value:.integer(4)),
                                 .init(oid:scalar,value:.gauge32(120))])
    let original = PowerSummary(catalog: catalog,time:sample(0))
    #expect(original.groups[1]?.nominal == 180 && original.groups[1]?.budget == nil)
    #expect(original.groups[1]?.usage == 0 && original.groups[2]?.usage == nil)
    #expect(original.groups[1]?.ports[3]?.watts == nil && original.groups[2]?.ports[3]?.status == 4)
    var field = try #require(catalog.definition(scalar,name:"Budget"))
    field.power = .budget
    field.unit = "W"
    let mapped = PowerSummary(catalog:catalog,time:sample(1),verified:[(field,120)])
    #expect(mapped.groups[1]?.budget == 120 && mapped.groups[1]?.usage == 0)
    #expect(PowerSummary(catalog: MetricCatalog([]),time:sample(0)).groups.isEmpty)
}
