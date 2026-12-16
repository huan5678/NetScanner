import Foundation
import Testing
@testable import ScannerCore

private func source(_ site: String = "A", unit: UInt8 = 1, table: ModbusTable = .holdingRegisters,
                    host: String = "device") -> ModbusTrend.Source {
    .init(siteID: site, hostKey: host, ip: "127.0.0.1", port: 502, unit: unit, table: table, interval: 5)
}

private func time(_ i: Int) -> Date { Date(timeIntervalSince1970: 1000 + Double(i) * 5) }

private func success(_ trend: inout ModbusTrend, _ i: Int) {
    let regs: [UInt16] = [220, 310, 484]
    trend.record(time(i), regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 100, wordSwap: false))
}

@Test func pollEventFakeDeviceReplay() throws {
    let server = try FakeModbusServer()
    let c = ModbusClient(host: 0x7f000001, port: server.port, timeout: 0.1)
    var tr = ModbusTrend(addresses: [1], source: source())
    for (i, unit) in [1,7,7,7,1,1,9,1].enumerated() {
        do {
            let regs = try c.read(.holdingRegisters, unit: UInt8(unit), start: 1, count: 1)
            tr.record(time(i), regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 1, wordSwap: false))
        } catch let error as ModbusError {
            tr.record(time(i), regs: nil, rows: nil, error: error)
        }
    }
    #expect(tr.failures == 4)
    #expect(tr.events.map(\.status) == [.timeout,.recovered,.exception(3,11),.recovered])
    #expect(tr.events.first?.count == 3)
    #expect(tr.events.first?.start == time(1))
    #expect(tr.events.first?.end == time(4))
    #expect(tr.series(0, since: time(0)).map(\.v) == [10,nil,nil,nil,10,10,nil,10])
    #expect(server.functions == Array(repeating: 3, count: 8))
}

@Test func pollEventPauseAndMixedErrors() {
    var tr = ModbusTrend(addresses: [100,101,102], source: source())
    success(&tr, 0)
    tr.record(time(1), regs: nil, rows: nil, error: .connect)
    tr.record(time(2), regs: nil, rows: nil, error: .timeout)
    tr.pause(at: time(3))
    tr.pause(at: time(4))
    success(&tr, 5)
    tr.record(time(6), regs: nil, rows: nil, error: .malformed)
    success(&tr, 7)
    #expect(tr.events.map(\.status) == [.connectionFailed,.timeout,.malformed,.recovered])
    #expect(tr.events[1].end == time(2))
    #expect(tr.total == 6 && tr.failures == 3 && tr.reads.count == 7)
    let changed = tr.reformatted(format: .uint32, wordSwap: true, start: 100, labels: [:])
    #expect(changed.events == tr.events && changed.source == tr.source)
    #expect(changed.reads[3].status == .paused)
}

@Test func pollEventFreshnessCSVAndReport() throws {
    let labels = [100: ModbusLabel(name: "T", scale: 0.1, offset: 1, unit: "°C"),
                  101: ModbusLabel(name: "P", scale: -1, unit: "kPa")]
    var tr = ModbusTrend(addresses: [100,101,102], source: source())
    success(&tr, 0)
    #expect(tr.isFresh(at: time(2), cycles: 3))
    #expect(!tr.isFresh(at: time(3), cycles: 3))
    #expect(!tr.isFresh(at: time(-1), cycles: 3))
    #expect(tr.evidence(matching: source(), at: time(3), cycles: 3, selected: [100], labels: labels) == nil)
    for i in 1...3 { tr.record(time(i), regs: nil, rows: nil, error: .timeout) }
    let point = tr.point(0, at: 3, now: time(3), cycles: 3, label: labels[100])
    #expect(point.current == nil && point.last == 23 && point.time == time(0) && point.expired)
    #expect(tr.evidence(matching: source(), at: time(3), cycles: 5, selected: [100], labels: labels) == nil)
    success(&tr, 4)
    #expect(tr.point(0, at: 2, now: time(2), cycles: 3, label: labels[100]).current == nil)
    for other in [source("B"), source(unit: 2), source(table: .inputRegisters), source(host: "another")] {
        #expect(tr.evidence(matching: other, at: time(4), cycles: 3, selected: [100], labels: labels) == nil)
    }
    let csv = tr.eventCSV(selected: [100,101], labels: labels, format: .uint16, wordSwap: false, start: 100)
    #expect(csv.count == 10 && csv[0].count == 14)
    #expect(Array(csv[0][5...12]) == ["100","T","0.1","1.0","°C","00DC","220","23.0"])
    #expect(csv[1][12] == "-310" && csv[1][9] == "kPa")
    #expect(csv[2][12].isEmpty && csv[2][13] == PollStatus.timeout.title)
    #expect(csv[8][13] == PollStatus.recovered.title)
    let item = try #require(tr.evidence(matching: source(), at: time(4), cycles: 3, selected: [100,101], labels: labels))
    #expect(item.readings.map(\.value) == [23,-310])
    #expect(item.time == time(4) && item.pollEvents == tr.events)
    let data = try JSONEncoder().encode(item)
    #expect(!String(decoding: data, as: UTF8.self).contains("regs"))
    let stored = try JSONDecoder().decode(ReportEvidence.self, from: data)
    let input = ReportInput(site: Site(id: "A", name: "Test"), snapshots: [], evidence: [stored], history: QualityHistory())
    var d = input.initial()
    d.sections = [.modbus]
    d.lower = 22
    d.upper = 24
    let report = AcceptanceReport(input, d)
    #expect(report.overall == .pass)
    #expect(report.tables.first?.rows.first?.last == "3")
    #expect(!report.checks[0].source.contains("127.0.0.1"))
}

@Test func pollEventDecimalPrecisionAndReformatting() throws {
    let labels = [100: ModbusLabel(name: "Flow", scale: 0.1, unit: "L/min")]
    var tr = ModbusTrend(addresses: [100,101], source: source())
    let regs: [UInt16] = [483, 42]
    tr.record(time(0), regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 100, wordSwap: false))
    let rows = tr.eventCSV(selected: [100], labels: labels, format: .uint16, wordSwap: false, start: 100)
    #expect(rows[0][12] == "48.3")
    let item = try #require(tr.evidence(matching: source(), at: time(0), cycles: 3, selected: [100], labels: labels))
    let input = ReportInput(site: Site(id: "A", name: "Test"), snapshots: [], evidence: [item], history: QualityHistory())
    var d = input.initial()
    d.sections = [.modbus]
    d.lower = 0
    d.upper = 48.3
    #expect(AcceptanceReport(input,d).overall == .pass)
    #expect(AcceptanceReport(input,d).checks[0].measured == "48.3 L/min")
    var floats = ModbusTrend(addresses: [100], source: source())
    let floatWords: [UInt16] = [0x3fa0, 0]
    floats.record(time(1), regs: floatWords, rows: ModbusFormat.float32.rows(floatWords, start: 100, wordSwap: false))
    let csv = floats.eventCSV(selected: [100], labels: [:], format: .float32, wordSwap: false, start: 100)
    #expect(csv[0][12] == "1.25")
}
