import Foundation
import Testing
@testable import ScannerCore

@Test func pointTemplateRoundTrip() throws {
    var label = ModbusLabel(name: "總量, \"測試\"\r\n二", scale: 0.125, offset: -1.5, unit: "kW,h")
    label.encoding = PointEncoding(type: "Float64", order: "GHEFCDAB", base: 1)
    let csv = PointTemplate.csv(PointTemplate.capture([65532:label], table: .inputRegisters, fallback: .init(.uint16, swap: false)))
    let e = try #require(PointTemplate.parse("\u{feff}" + csv).first)
    #expect(e.label == label && e.table == .inputRegisters && e.address == 65532)
    #expect(!csv.contains("host") && !csv.contains("Unit ID"))
}

@Test func pointTemplateInvalidLines() throws {
    let csv = PointTemplate.header + "\n" + """
    1,holdingRegisters,2,0,"電
    壓",UInt32,ABCD,1,0,V
    1,holdingRegisters,4,1,重疊,UInt16,AB,1,0,V
    1,inputRegisters,65535,0,超界,Float32,ABCD,1,0,V
    1,coils,1,0,無效,UInt16,AB,nan,0,V
    1,inputRegisters,1,0,無效,Float32,ABC,1,0,V
    2,coils,1,0,版本,UInt16,AB,1,0,V
    1,inputRegisters,1,0,"未結束
    """
    let entries = try PointTemplate.parse(csv)
    #expect(entries.map(\.id) == [2,4,5,6,7,8,9])
    #expect(entries.allSatisfy { $0.error != nil })
    #expect(throws: ModbusError.self) { try PointTemplate.parse("password,ip") }
}

@Test func pointTemplateReviewAndIsolation() throws {
    let suite = UUID().uuidString
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    let table = ModbusTable.holdingRegisters
    let host = Site(name: "工廠").key("meter")
    let old = ModbusLabel(name: "舊")
    ModbusLabels.save([102:old], host: host, unit: 2, table: table, defaults: d)
    let entries = try PointTemplate.parse(PointTemplate.example)
    let before = PointTemplate.load(host: host, unit: 2, defaults: d)
    let rows = PointTemplate.review(entries, against: before)
    #expect(rows.map(\.status) == [1,1,2,1,1])
    #expect(PointTemplate.load(host: host, unit: 2, defaults: d) == before)
    try PointTemplate.apply(rows, replacing: [], snapshot: before, host: host, unit: 2, defaults: d)
    let after = PointTemplate.load(host: host, unit: 2, defaults: d)
    #expect(after[table]?[102] == old)
    #expect(throws: ModbusError.self) {
        try PointTemplate.apply(rows, replacing: [4], snapshot: before, host: host, unit: 2, defaults: d)
    }
    try PointTemplate.apply(PointTemplate.review(entries, against: after), replacing: [4], snapshot: after, host: host, unit: 2, defaults: d)
    #expect(PointTemplate.load(host: host, unit: 2, defaults: d)[table]?[102]?.encoding?.order == "CDAB")
    #expect(PointTemplate.load(host: host, unit: 1, defaults: d)[table]?.isEmpty == true)
    #expect(PointTemplate.load(host: "meter", unit: 2, defaults: d)[table]?.isEmpty == true)
    #expect(PointTemplate.review(entries, against: [table:[103:old]])[2].status == 3)
}

@Test func pointTemplateReadAndTrend() throws {
    let entries = try PointTemplate.parse(PointTemplate.example)
    let labels = Dictionary(uniqueKeysWithValues: entries.map { ($0.address, $0.label) })
    let regs: [UInt16] = [2305,130,0,0x41cc,0,105,5000]
    let rows = ModbusFormat.uint16.pointRows(regs, start: 100, wordSwap: false, labels: labels)
    #expect(rows.map(\.value) == ["2305","130","25.5","105","5000"])
    var trend = ModbusTrend(addresses: rows.map(\.address))
    let now = Date()
    trend.record(now, regs: regs, rows: rows)
    #expect(trend.series(2, since: now).first?.v == 25.5)
    let csv = trend.csvRows(format: .uint16, wordSwap: false, start: 100, labels: labels)
    #expect(csv[0].suffix(2) == ["線電壓","230.5"])
    #expect(csv[2][5] == "25.5")
    #expect(csv[2][4] == "總有功功率" && labels[102]?.unit == "kW")
    #expect(ModbusFormat.uint16.pointRows([0], start: 102, wordSwap: false, labels: labels).isEmpty)
}

@Test func pointTemplateOldLabelAndOrders() throws {
    let legacy = try JSONDecoder().decode(ModbusLabel.self, from: Data(#"{"name":"舊","scale":1,"offset":0,"unit":"V"}"#.utf8))
    #expect(legacy.encoding == nil)
    for (order, value) in zip(["ABCD","BADC","CDAB","DCBA"],[0x12345678,0x34127856,0x56781234,0x78563412]) {
        var label = legacy
        label.encoding = PointEncoding(type: "UInt32", order: order, base: 0)
        #expect(ModbusFormat.uint16.pointRows([0x1234,0x5678], start: 0, wordSwap: false, labels: [0:label]).first?.value == String(value))
    }
}

@Test func pointTemplateRebuildPreservesSamples() throws {
    var trend = ModbusTrend(addresses: [100,101])
    let now = Date()
    let regs: [UInt16] = [0,0x41cc]
    trend.record(now, regs: regs, rows: ModbusFormat.uint16.rows(regs, start: 100, wordSwap: false))
    trend.record(now.addingTimeInterval(1), regs: nil, rows: nil)
    var label = ModbusLabel(name: "=1+2", unit: "'V")
    label.encoding = PointEncoding(.float32, swap: true)
    let result = trend.reformatted(format: .uint16, wordSwap: false, start: 100, labels: [100:label])
    #expect(result.total == 2 && result.failures == 1 && result.addresses == [100])
    #expect(result.reads.first?.values == [25.5])
    #expect(result.reads.last?.values == nil)
    let csv = PointTemplate.csv(PointTemplate.capture([100:label], table: .holdingRegisters, fallback: .init(.uint16, swap: false)))
    #expect(csv.contains("'=1+2"))
    #expect(try PointTemplate.parse(csv).first?.label == label)
    #expect(ModbusFormat.uint16.pointRows([5,6], start: 101, wordSwap: false, labels: [100:label]).map(\.address) == [102])
}
