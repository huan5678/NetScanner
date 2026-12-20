import Foundation
import Testing
@testable import ScannerCore

private let now = Date(timeIntervalSince1970: 5000000)
private func assetList(_ n: Int) throws -> [Asset] {
    var ledger = AssetLedger(siteID: "A")
    let inputs = (1...n).map { i -> AssetEvidence in
        let mac = String(format:"00:11:22:33:%02X:%02X", i/256, i%256)
        return AssetEvidence(source:.inventory, sourceID:String(i), address: DeviceAddress("192.0.2.\(i%250+1)")!,
                             mac:mac, observed:now, name:"Device-\(i)", assetNumber:"A-\(i)")
    }
    try ledger.ingest(inputs, siteID: "A")
    return ledger.assets
}

private func wire(_ parent: Asset, _ child: Asset, _ port: String, _ status: WireConfidence = .verified, age: Double = 0) -> Wire {
    Wire(port: SwitchPort(device:parent.id,slot:port)!, target:child.id, source:"Rack A", time:now.addingTimeInterval(-age), claim:status)
}

@Test func topologySharedIndirectAndStaleNeverBecomeDirect() throws {
    let a = try assetList(7)
    let wires = [wire(a[0],a[1],"GI1/1"),wire(a[0],a[2],"GI1/1"),
                 wire(a[0],a[3],"GI2/1"),wire(a[3],a[4],"GI2/5",.indirect),
                 wire(a[3],a[5],"GI2/6",age:32*86400),wire(a[3],a[6],"GI2/7",.inferred)]
    let graph = TopologyGraph(assets:a, wires:wires, now:now)
    #expect(wires.compactMap { graph.states[$0.id] } == [.shared,.shared,.verified,.indirect,.stale,.inferred])
    #expect(graph.layers.count == 3 && graph.layers.flatMap { $0 }.count == 7)
    let cycle = [wire(a[1],a[0],"GI1/2"),wire(a[0],a[1],"GI1/3")]
    let cyclic = TopologyGraph(assets:a,wires:cycle,now:now)
    #expect(cyclic.states.values.allSatisfy { $0 == .conflicting })
}

@Test func topologyManualImportAndUndo() throws {
    let a = try assetList(4)
    let ids = Set(a.map(\.id))
    var topology = Topology(siteID:"A")
    let manual = wire(a[0],a[2],"GI1/1",.manual)
    let imported = wire(a[1],a[2],"GI2/1")
    try topology.apply([manual],assets:ids)
    try topology.apply([imported],assets:ids)
    try topology.apply([imported],assets:ids)
    #expect(topology.wires.count == 2 && topology.wires.first == manual)
    let graph = TopologyGraph(assets:a,wires:topology.wires,now:now)
    #expect(graph.states.values.allSatisfy { $0 == .conflicting })
    let csv = SiteCSV.encode(topology.export)
    let restored = try Topology.parse(csv,site:Site(id:"A",name:"One"),assets:a)
    #expect(restored.map(\.port) == topology.wires.map(\.port))
    #expect(throws: Error.self) { try Topology.parse(csv,site:Site(id:"B",name:"Two"),assets:a) }
    let correction = wire(a[0],a[2],"GI1/4",.manual)
    try topology.apply([correction],assets:ids,correcting:true)
    #expect(topology.wires == [correction])
    topology.undo()
    #expect(topology.wires == [manual,imported])
    topology.undo()
    #expect(topology.wires == [manual])
}

@Test func topologyCalibratedSlotAndComparison() throws {
    let a = try assetList(3)
    let p = PanelPort.resolve([NetInterface(index: 9,name:"Gi1/0/1", up:true,speedMbps:1000),
                               NetInterface(index: 17,name:"Gi2/0/1",up:true,speedMbps:1000)])
    let first = try #require(SwitchPort(device:a[0].id,slot:"Gi1/0/1"))
    var layout = PortLayout(count:2)
    #expect(first.panelPort(p,layout:layout)?.index == 9)
    layout.exchange("GI1/0/1","GI2/0/1")
    #expect(first.panelPort(p,layout:layout)?.index == 17)
    #expect(SwitchPort(device:a[0].id,slot:"GI/1")?.slot == "GI/1")
    var old = ScanSnapshot(siteID:"A",targets:[],ports:[],observed:[])
    let legacy = try JSONEncoder().encode(old)
    var new = ScanSnapshot(siteID:"A",targets:[],ports:[],observed:[])
    new.topology = [wire(a[0],a[2],"GI1/3")]
    #expect(TopologyGraph.compare(try JSONDecoder().decode(ScanSnapshot.self,from:legacy),new) == nil)
    old.topology = [wire(a[1],a[2],"GI1/1")]
    let changes = try #require(TopologyGraph.compare(old,new))
    #expect(changes.count == 1 && changes[0].id == a[2].id)
}

@Test func topologyLargeGraphAndSiteIsolation() throws {
    let assets = try assetList(1200)
    let edges = (1..<1200).map { wire(assets[0],assets[$0],"Gi1/\($0)") }
    let graph = TopologyGraph(assets:assets,wires:edges,now:now)
    #expect(graph.layers.count == 2 && graph.layers[1].count == 1199)
    #expect(graph.states.values.allSatisfy { $0 == .verified })
    let (visible, count) = graph.page(12, matching:Set(assets.map(\.id)), focus:nil)
    #expect(count == 150 && visible.count == 9 && visible.contains(assets[0].id))
    let search = graph.page(0, matching:[assets[500].id], focus:nil).0
    #expect(search == [assets[0].id,assets[500].id])
    var wrong = Topology(siteID:"B")
    #expect(throws: Error.self) { try wrong.apply(edges, assets: []) }
    #expect(wrong.wires.isEmpty)
}

@Test func downstreamAlertsOnlyMuteOneReliableFailedParent() throws {
    let a = try assetList(4)
    let good = wire(a[0],a[2],"Gi1")
    func muted(_ list: [Wire], _ down: Set<UUID>) -> Bool {
        TopologyGraph(assets:a,wires:list,now:now).suppresses(a[2].id,failed:down)
    }
    let down: Set<UUID> = [a[0].id]
    #expect(muted([good],down))
    #expect(!muted([good],[]))
    #expect(!muted([good,wire(a[1],a[2],"Gi2")],down))
    #expect(!muted([good,wire(a[2],a[0],"Gi2")],down))
    #expect(!muted([good,wire(a[0],a[3],"Gi1")],down))
    #expect(!muted([wire(a[0],a[2],"Gi1",.inferred)],down))
    #expect(!muted([wire(a[0],a[2],"Gi1",age:32*86400)],down))
}
