import Foundation
import Testing
@testable import ScannerCore

@Test func exactSimulationAndOrders() throws {
    var s = DecodeCase()
    #expect(try s.run().map(\.outcome) == [.match,.match,.gap,.match])
    for (order,input) in [("ABCD","41C8 0000"),("BADC","C841 0000"),("CDAB","0000 41C8"),("DCBA","0000 C841")] {
        s.order = order
        s.input = input+",25"
        #expect(try s.run().first?.outcome == .match)
    }
    s.type = "UInt16"
    s.order = "BA"
    s.input = "0100,1"
    #expect(try s.run().first?.outcome == .match)
    s.type = "UInt64"
    s.order = "ABCDEFGH"
    s.input = "FFFF FFFF FFFF FFFF,18446744073709551615\nFFFF FFFF FFFF FFFF,18446744073709551614"
    #expect(try s.run().map(\.outcome) == [.match,.mismatch])
    s.type = "Float64"
    s.order = "GHEFCDAB"
    s.input = "0000 0000 0000 3FF0,1"
    #expect(try s.run().first?.outcome == .match)
    s.type = "Int16"
    s.order = "AB"
    s.input = "1111111111111111,-1"
    s.radix = 2
    #expect(try s.run().first?.outcome == .match)
}

@Test func simulationDoesNotTurnGapsOrInvalidRowsIntoPasses() throws {
    var s = DecodeCase()
    for p in DecodeCase.Pattern.allCases {
        s.generate(p)
        let results = try s.run()
        #expect(results.count == 24)
        #expect(results.filter { $0.outcome == .gap }.count == (p == .interruption ? 5 : 0))
        #expect(results.allSatisfy { $0.outcome == .match || $0.outcome == .gap })
        let other = try JSONDecoder().decode(DecodeCase.self,from:JSONEncoder().encode(s))
        #expect(other == s)
    }
    try s.loadCSV("registers,expected\n100,10.1\n65536,0\n-,\n2,NaN\n1,\n1 2,3\n")
    s.tolerance = "0.1"
    #expect(try s.run().map(\.outcome) == [.match,.invalid,.gap,.invalid,.unchecked,.invalid])
    #expect(try s.report().dropFirst().allSatisfy { $0.first == String(localized:"模擬，禁止用於驗收") })
    #expect(throws: (any Error).self) { try s.loadCSV("bad\nbad") }
    s.input = String(repeating:"100,10\n",count:1001)
    #expect(throws: (any Error).self) { try s.run() }
}

@Test func optInRegistersRoundTripAndStayOutOfMaskedArchives() throws {
    let site = Site(id:"QA",name:"QA")
    let t = Date(timeIntervalSince1970:1_700_000_000)
    var trend = ModbusTrend(addresses:[102],source:.init(siteID:site.id,hostKey:"test",ip:"192.0.2.21",port:502,
                              unit:1,table:.holdingRegisters,interval:1),registerStart:100)
    let words: [UInt16] = [0x41C8,0]
    let rows = ModbusFormat.float32.rows(words,start:102,wordSwap:false)
    trend.record(t,regs:[0xAAAA,0xBBBB]+words,rows:rows)
    trend.record(t.addingTimeInterval(1),regs:nil,rows:nil,error:.timeout)
    let input = ReplayInput(site:site,devices:[],snapshots:[],history:.init(),evidence:[],project:nil,trends:[(trend,[:])])
    var selection = ReplaySelection(input:input,window:DateInterval(start:t,duration:15))
    selection.kinds = [.modbus]
    func roundTrip() throws -> ReplayArchive {
        try ReplayArchive.decode(ReplayArchive(input:input,selection:selection).encoded())
    }
    var simulation = DecodeCase()
    let old = try roundTrip()
    #expect(old.version == 1)
    #expect(throws: (any Error).self) { try simulation.loadSamples(old.entries) }
    selection.includeRegisters = true
    let masked = try roundTrip()
    #expect(masked.entries.allSatisfy { $0.registers == nil })
    #expect(masked.version == 1)
    selection.masked = false
    let archive = try roundTrip()
    #expect(archive.version == 2)
    #expect(archive.entries.map(\.registers) == [words,nil])
    try simulation.loadSamples(archive.entries)
    #expect(simulation.input == "41C8 0000,\n-,")
    #expect(try simulation.run().map(\.outcome) == [.unchecked,.gap])
}
