import Foundation
import Testing
@testable import ScannerCore

private func installation() throws -> (RackLedger,RackMount,RackMount,RackMount) {
    var ledger = RackLedger()
    var cabinet = Cabinet()
    cabinet.name = "A"; cabinet.units = 12
    try ledger.put(cabinet)
    var a = RackMount(cabinet:cabinet.id)
    a.name = "SW"; a.start = 12; a.asset = UUID()
    var patch = RackMount(cabinet:cabinet.id)
    patch.name = "PP"; patch.start = 10; patch.panel = true; patch.reversed = true
    var b = RackMount(cabinet:cabinet.id)
    b.name = "NAS"; b.start = 2; b.height = 3; b.rear = true
    for x in [a,patch,b] { try ledger.put(x) }
    return (ledger,a,patch,b)
}

@Test func overlappingUnitsBoundsAndPhysicalIdentity() throws {
    var (ledger,a,_,b) = try installation()
    b.start = 8
    #expect(throws:RackError.overlap) { try ledger.put(b) }
    a.height = 2
    #expect(throws:RackError.invalid) { try ledger.put(a) }
    b.start = 1
    b.asset = a.asset
    #expect(throws:RackError.duplicate) { try ledger.put(b) }
    #expect(ledger.mounts[2].start == 2)
}

@Test func traceThroughPanelBothDirectionsAndPreserveOpenEnds() throws {
    var (ledger,a,p,b) = try installation()
    let first = RackJack(a.id,port:4)
    let front = RackJack(p.id,port:3)
    let rear = RackJack(p.id,port:22,rear:true)
    let last = RackJack(b.id,port:1,rear:true)
    var selfLoop = RackCable(first,RackJack(a.id,port:3))
    selfLoop.number = "Loop"
    #expect(throws:RackError.loop) { try ledger.put(selfLoop) }
    var one = RackCable(first,front)
    one.number = "C01"
    try ledger.put(one)
    #expect(ledger.trace(from:first).openEnds == [rear])
    var two = RackCable(rear,last)
    two.fiber = true; two.specification = "OS2"; two.cores = 12; two.number = "C02"
    try ledger.put(two)
    let path = ledger.trace(from:first)
    #expect(path.hops.map(\.jack) == [first,front,rear,last])
    #expect(path.hops.compactMap(\.via) == [one.id,two.id])
    #expect(ledger.trace(from:last).hops.map(\.jack) == [last,rear,front,first])
    #expect(path.openEnds.isEmpty)
    #expect(throws:RackError.inUse) { try ledger.removeMount(p.id) }
    var duplicate = RackCable(first,RackJack(p.id))
    duplicate.number = "C03"
    #expect(throws:RackError.occupied) { try ledger.put(duplicate) }
    ledger.disconnect(two.id)
    #expect(ledger.trace(from:front).openEnds == [rear])
}

@Test func rejectLoopAndDoNotOverwriteLinks() throws {
    var (ledger,a,p,_) = try installation()
    a.panel = true; a.asset = nil
    try ledger.put(a)
    var cable = RackCable(RackJack(a.id),RackJack(p.id))
    cable.number = "one"
    try ledger.put(cable)
    var loop = RackCable(RackJack(a.id,rear:true),RackJack(p.id,port:24,rear:true))
    loop.number = "two"
    #expect(throws:RackError.loop) { try ledger.put(loop) }
    #expect(ledger.cables == [cable])
}

@Test func evidenceFreezesObservedPathAndCableCodeExpires() throws {
    var (ledger,a,p,_) = try installation()
    var item = RackCable(RackJack(a.id),RackJack(p.id))
    item.number = "TEST"
    try ledger.put(item)
    let data = Data("ID,test\nTEST,demo\n".utf8)
    let proof = try CableProof(cable:item.id,source:"fixture.csv",kind:.csv,bytes:data)
    try ledger.attach(proof)
    var labels = LabelRegister()
    try labels.record(.issue,devices:[item.id])
    let code = try #require(labels.code(for:item.id))
    item.second.port = 2
    try ledger.put(item)
    let copy = try JSONDecoder().decode(RackLedger.self,from:JSONEncoder().encode(ledger))
    #expect(copy.proofs.first?.recordedPath?.contains("PP · F1") == true)
    #expect(copy.changes.last?.after.contains("PP · F2") == true)
    #expect(labels.resolve(code,allowed:Set(copy.cables.map(\.id))) == item.id)
    ledger.disconnect(item.id)
    #expect(labels.resolve(code,allowed:Set(ledger.cables.map(\.id))) == nil)
    #expect(throws:(any Error).self) { try ledger.attach(proof) }
    #expect(throws:(any Error).self) { try CableProof(cable:item.id,source:"bad.pdf",kind:.pdf,bytes:data) }
}
