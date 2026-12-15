import Foundation
import Testing
@testable import ScannerCore

/// 測試用 Modbus TCP 伺服器：unit 1 與 255 有 100 個 coil／holding register；unit 7 模擬閘道器後方沒回應的裝置。
final class FakeModbusServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var received: [UInt8] = []
    var functions: [UInt8] { lock.withLock { received } }
    private var registers = (0..<100).map { UInt16($0 * 10) }
    private var coils = [Bool](repeating: false, count: 100)

    init() throws {
        listenFD = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        var on: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = listenFD
        try withUnsafeMutablePointer(to: &addr) { p in
            try p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(bind(fd, $0, len) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &len) == 0)
            }
        }
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                Thread.detachNewThread { self.serve(c) }
            }
        }
    }

    deinit { close(listenFD) }

    var holding: [UInt16] { lock.withLock { registers } }
    var coilState: [Bool] { lock.withLock { coils } }

    private func serve(_ c: Int32) {
        defer { close(c) }
        while true {
            var h = [UInt8](repeating: 0, count: 7)
            guard recv(c, &h, 7, MSG_WAITALL) == 7 else { return }
            let len = Int(h[4]) << 8 | Int(h[5])
            var pdu = [UInt8](repeating: 0, count: len - 1)
            guard recv(c, &pdu, len - 1, MSG_WAITALL) == len - 1 else { return }
            lock.withLock { received.append(pdu[0]) }
            let unit = h[6]
            if unit == 7 { continue }                              // 沒回應
            var reply = handle(pdu)
            if unit != 1 && unit != 255 { reply = [pdu[0] | 0x80, 0x0B] }   // 閘道器：後方沒這台
            let out = Array(h[0..<4]) + [UInt8((reply.count + 1) >> 8), UInt8((reply.count + 1) & 0xFF), unit] + reply
            _ = send(c, out, out.count, 0)
        }
    }

    private func handle(_ p: [UInt8]) -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        let fn = p[0]
        func u16(_ i: Int) -> Int { Int(p[i]) << 8 | Int(p[i + 1]) }
        func ex(_ code: UInt8) -> [UInt8] { [fn | 0x80, code] }
        switch fn {
        case 1, 3:
            let start = u16(1), n = u16(3)
            guard start + n <= 100 else { return ex(2) }
            if fn == 3 { return [3, UInt8(n * 2)] + registers[start..<start + n].flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } }
            var bytes = [UInt8](repeating: 0, count: (n + 7) / 8)
            for i in 0..<n where coils[start + i] { bytes[i / 8] |= 1 << (i % 8) }
            return [1, UInt8(bytes.count)] + bytes
        case 5:
            guard u16(1) < 100 else { return ex(2) }
            coils[u16(1)] = p[3] == 0xFF
            return p
        case 6:
            guard u16(1) < 100 else { return ex(2) }
            registers[u16(1)] = UInt16(u16(3))
            return p
        case 15:
            let start = u16(1), n = u16(3)
            guard start + n <= 100 else { return ex(2) }
            for i in 0..<n { coils[start + i] = p[6 + i / 8] >> (i % 8) & 1 == 1 }
            return Array(p[0..<5])
        case 16:
            let start = u16(1), n = u16(3)
            guard start + n <= 100 else { return ex(2) }
            for i in 0..<n { registers[start + i] = UInt16(u16(6 + i * 2)) }
            return Array(p[0..<5])
        case 0x2B:
            // 一次只回一個物件，用「還有更多」測試分段讀取
            let objs: [(UInt8, String)] = [(0, "NetScan Labs"), (1, "MB-100"), (2, "v1.2")]
            let start = Int(p[3])
            guard start < objs.count else { return ex(2) }
            let (id, text) = objs[start]
            let more: UInt8 = start + 1 < objs.count ? 0xFF : 0x00
            return [0x2B, 0x0E, 0x01, 0x01, more, more == 0xFF ? UInt8(start + 1) : 0, 1, id, UInt8(text.utf8.count)] + Array(text.utf8)
        default:
            return ex(1)
        }
    }
}

@Test func modbusFramesMatchSpec() {
    // 讀 holding registers：transaction 0x0001、protocol 0、長度 6、unit 1、FC 3、起始 0x006B、數量 3
    #expect(ModbusClient.frame(tx: 1, unit: 1, pdu: ModbusClient.readPDU(3, start: 0x6B, count: 3))
        == [0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x01, 0x03, 0x00, 0x6B, 0x00, 0x03])
    #expect(ModbusClient.readPDU(1, start: 0x13, count: 0x13) == [0x01, 0x00, 0x13, 0x00, 0x13])
}

@Test func modbusAgainstFakeServer() throws {
    let server = try FakeModbusServer()
    let c = ModbusClient(host: IPv4.parse("127.0.0.1")!, port: server.port, timeout: 1)

    // 讀取
    #expect(try c.read(.holdingRegisters, unit: 1, start: 2, count: 3) == [20, 30, 40])
    // 寫單一與多個 register，再讀回
    try c.writeRegister(unit: 1, address: 5, 0xBEEF)
    try c.writeRegisters(unit: 1, start: 10, [1, 2, 65535])
    #expect(server.holding[5] == 0xBEEF && Array(server.holding[10...12]) == [1, 2, 65535])
    #expect(try c.read(.holdingRegisters, unit: 1, start: 10, count: 3) == [1, 2, 65535])
    // coil：單一、多個（跨 byte 邊界），讀回位元順序要對
    try c.writeCoil(unit: 1, address: 0, true)
    try c.writeCoils(unit: 1, start: 7, [true, false, true])
    #expect(try c.read(.coils, unit: 1, start: 0, count: 10) == [1, 0, 0, 0, 0, 0, 0, 1, 0, 1])
    #expect(server.coilState[7] && !server.coilState[8] && server.coilState[9])
    // 例外：位址超出範圍
    #expect(throws: ModbusError.exception(function: 3, code: 2)) { try c.read(.holdingRegisters, unit: 1, start: 99, count: 5) }
    // 例外之後連線仍可用
    #expect(try c.read(.holdingRegisters, unit: 255, start: 0, count: 1) == [0])
    // 數量檢查在送出前就擋下
    #expect(throws: ModbusError.self) { try c.read(.holdingRegisters, unit: 1, start: 0, count: 126) }
    // 裝置識別（分三段回來）
    #expect(try c.deviceIdentification(unit: 1) == [0: "NetScan Labs", 1: "MB-100", 2: "v1.2"])
    // Unit ID 探測：1 有、9 是閘道器回 0x0B（視為不存在）、7 沒回應
    #expect(c.probeUnit(1) == .responds)
    #expect(c.probeUnit(9) == .absent)
    #expect(c.probeUnit(7) == .absent)
    // 沒回應之後會自動重連
    #expect(try c.read(.holdingRegisters, unit: 1, start: 0, count: 1) == [0])
}

@Test func modbusBannerDuringScan() async throws {
    let server = try FakeModbusServer()
    // 掃描用的辨識函式會先試 unit 255
    let banner = await NetScan.modbusBanner(IPv4.parse("127.0.0.1")!, timeout: 1, port: server.port)
    #expect(banner == "NetScan Labs MB-100 v1.2")
}

@Test func modbusFormatsAndInput() throws {
    let regs: [UInt16] = [0x4049, 0x0FDB, 0xFFFF, 0xFFFE]
    #expect(ModbusFormat.int16.rows([0xFFFF], start: 0, wordSwap: false).first?.value == "-1")
    #expect(ModbusFormat.hex.rows([0x00FF], start: 4, wordSwap: false).first == .init(address: 4, raw: "00FF", value: "0x00FF"))
    let f = ModbusFormat.float32.rows(regs, start: 100, wordSwap: false)
    #expect(f.count == 2 && f[0].address == 100 && f[0].value.hasPrefix("3.14159"))
    #expect(ModbusFormat.int32.rows([0xFFFE, 0xFFFF], start: 0, wordSwap: true).first?.value == "-2")
    #expect(ModbusFormat.uint32.rows([0x0001, 0x0000], start: 0, wordSwap: false).first?.value == "65536")
    #expect(try ModbusFormat.parseValues("1, 0x10, -1  65535", coils: false) == [1, 16, 65535, 65535])
    #expect(try ModbusFormat.parseValues("1 0 1", coils: true) == [1, 0, 1])
    #expect(throws: ModbusError.self) { try ModbusFormat.parseValues("2", coils: true) }
    #expect(throws: ModbusError.self) { try ModbusFormat.parseValues("70000", coils: false) }
    #expect(try ModbusFormat.parseUnits("1-3, 247, 2") == [1, 2, 3, 247])
    #expect(throws: ModbusError.self) { try ModbusFormat.parseUnits("5-2") }
    #expect(throws: ModbusError.self) { try ModbusFormat.parseUnits("300") }
}

/// 對實際的 Modbus TCP 裝置做唯讀測試（預設略過）：
/// NETSCAN_MODBUS=192.168.1.50:502 swift test --filter liveModbus
@Test(.enabled(if: ProcessInfo.processInfo.environment["NETSCAN_MODBUS"] != nil))
func liveModbus() throws {
    let target = ProcessInfo.processInfo.environment["NETSCAN_MODBUS"]!.split(separator: ":")
    let host = try #require(IPv4.parse(target[0]))
    let c = ModbusClient(host: host, port: target.count > 1 ? UInt16(target[1])! : 502)
    for unit: UInt8 in [1, 255] {
        print("unit \(unit) probe:", c.probeUnit(unit))
        print("unit \(unit) device id:", (try? c.deviceIdentification(unit: unit)) ?? [:])
        print("unit \(unit) holding 0..<5:", (try? c.read(.holdingRegisters, unit: unit, start: 0, count: 5)) ?? [])
    }
    #expect(c.probeUnit(1) != .absent || c.probeUnit(255) != .absent)
}

@Test func modbusTrendRecordsSeriesStatsAndCSV() {
    let fmt = ModbusFormat.hex
    var tr = ModbusTrend(addresses: [100, 101])
    let t0 = Date(timeIntervalSince1970: 1_000)
    tr.record(t0, regs: [10, 1], rows: fmt.rows([10, 1], start: 100, wordSwap: false))
    tr.record(t0.addingTimeInterval(1), regs: nil, rows: nil)
    tr.record(t0.addingTimeInterval(2), regs: [30, 1], rows: fmt.rows([30, 1], start: 100, wordSwap: false))
    #expect(tr.total == 3 && tr.failures == 1)
    #expect(tr.series(0, since: t0).map(\.v) == [10, nil, 30])   // Hex 用原始值畫圖
    #expect(tr.stats(0, since: t0) == .init(min: 10, max: 30, avg: 20, first: 10, last: 30))
    #expect(tr.stats(0, since: t0.addingTimeInterval(1.5))?.min == 30)

    let csv = tr.csvRows(format: .uint16, wordSwap: false, start: 100)
    #expect(csv.count == 6)
    #expect(Array(csv[0][1...]) == ["100", "000A", "10", "", ""])
    #expect(Array(csv[2][1...]) == ["100", "", "", "", ""])   // 失敗的那次留空

    let labeled = tr.csvRows(format: .uint16, wordSwap: false, start: 100, labels: [100: ModbusLabel(name: "溫度", scale: 0.1, unit: "°C")])
    #expect(Array(labeled[0][1...]) == ["100", "000A", "10", "溫度", "1.0"])
    #expect(Array(labeled[1][1...]) == ["101", "0001", "1", "", ""])   // 沒有標籤的位址後兩欄留空
    #expect(Array(labeled[2][1...]) == ["100", "", "", "溫度", ""])

    for i in 0..<(ModbusTrend.keep + 5) { tr.record(t0.addingTimeInterval(Double(10 + i)), regs: [1, 1], rows: fmt.rows([1, 1], start: 100, wordSwap: false)) }
    #expect(tr.reads.count == ModbusTrend.keep)
}

@Test func modbusLabelConvertsAndParses() throws {
    let t = ModbusLabel(name: "溫度", scale: 0.1, unit: "°C")
    #expect(t.apply(235) == 23.5)
    #expect(t.decimals == 1 && t.plain(235) == "23.5")
    #expect(ModbusLabel(name: "電流", scale: 0.01).decimals == 2)
    #expect(ModbusLabel(name: "轉速").decimals == 0)
    #expect(ModbusLabel(name: "溫度", scale: 0.1, offset: -40).plain(650) == "25.0")
    #expect(ModbusLabel(name: "x", scale: 0.25).decimals == 2)

    #expect(try ModbusLabel.parse(name: " ", scale: "", offset: "", unit: "") == nil)   // 全部留白 = 沒有標籤
    #expect(try ModbusLabel.parse(name: "壓力", scale: "", offset: "", unit: "kPa") == ModbusLabel(name: "壓力", unit: "kPa"))
    #expect(try ModbusLabel.parse(name: "", scale: "0.1", offset: "-40", unit: "") == ModbusLabel(name: "", scale: 0.1, offset: -40))
    #expect(throws: ModbusError.self) { try ModbusLabel.parse(name: "a", scale: "abc", offset: "", unit: "") }
    #expect(throws: ModbusError.self) { try ModbusLabel.parse(name: "a", scale: "1", offset: "x", unit: "") }
}

@Test func modbusLabelsSaveAndLoadPerHostUnitTable() throws {
    let d = try #require(UserDefaults(suiteName: "modbus-labels-test"))
    defer { d.removePersistentDomain(forName: "modbus-labels-test") }
    let labels = [0: ModbusLabel(name: "溫度", scale: 0.1, unit: "°C"), 4: ModbusLabel(name: "轉速", unit: "rpm")]
    ModbusLabels.save(labels, host: "AA:BB:CC:DD:EE:FF", unit: 1, table: .holdingRegisters, defaults: d)
    #expect(ModbusLabels.load(host: "AA:BB:CC:DD:EE:FF", unit: 1, table: .holdingRegisters, defaults: d) == labels)
    #expect(ModbusLabels.load(host: "AA:BB:CC:DD:EE:FF", unit: 2, table: .holdingRegisters, defaults: d).isEmpty)
    #expect(ModbusLabels.load(host: "AA:BB:CC:DD:EE:FF", unit: 1, table: .inputRegisters, defaults: d).isEmpty)
    ModbusLabels.save([:], host: "AA:BB:CC:DD:EE:FF", unit: 1, table: .holdingRegisters, defaults: d)
    #expect(ModbusLabels.load(host: "AA:BB:CC:DD:EE:FF", unit: 1, table: .holdingRegisters, defaults: d).isEmpty)
}

@MainActor @Test func registerPreviewOrdersAndLegacyFormats() throws {
    let regs: [UInt16] = [0xCC41, 0, 0x8001]
    let p = try #require(RegisterPreview(registers: regs, start: 101))
    #expect(p.comparisons.map(\.id) == ["ABCD", "BADC", "CDAB", "DCBA"])
    #expect(p.comparisons.map(\.hex) == ["CC41 0000", "41CC 0000", "0000 CC41", "0000 41CC"])
    #expect(p.comparisons[1].floating == "25.5")
    #expect(p.comparisons[0].signed == "-868155392")
    for swap in [false, true] {
        let c = p.comparisons[swap ? 2 : 0]
        for (format, value) in [(ModbusFormat.float32, c.floating), (.int32, c.signed), (.uint32, c.unsigned)] {
            #expect(format.rows(regs, start: 101, wordSwap: swap).first?.value == value)
        }
    }
    p.select(102)
    #expect(p.raw == "0000 8001")
    #expect(p.manualNumber == 103)
    p.oneBased = false
    #expect(p.manualNumber == 102 && p.address == 102)
    p.select(103)
    #expect(p.comparisons.isEmpty)
    #expect((0..<16).filter { (p.word >> $0) & 1 == 1 } == [0, 15])
    p.select(104)
    #expect(p.address == 103 && p.registers == regs)
}

@MainActor @Test func registerPreviewWideBoundaries() throws {
    let p = try #require(RegisterPreview(registers: [0x4039, 0x8000, 0, 0, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF], start: 65528))
    p.wide = true
    #expect(p.comparisons.map(\.id) == ["ABCDEFGH", "BADCFEHG", "GHEFCDAB", "HGFEDCBA"])
    #expect(p.comparisons.map(\.hex) == ["4039 8000 0000 0000", "3940 0080 0000 0000", "0000 0000 8000 4039", "0000 0000 0080 3940"])
    #expect(p.comparisons[0].floating == "25.5")
    p.select(65532)
    #expect(p.comparisons[0].signed == "-1")
    #expect(p.comparisons[0].unsigned == String(UInt64.max))
    p.select(65533)
    #expect(p.comparisons.isEmpty && p.raw == "FFFF FFFF FFFF")
    p.select(65535)
    #expect(p.manualNumber == 65536)
    #expect(RegisterPreview(registers: [], start: 0) == nil)
    #expect(RegisterPreview(registers: [1, 2], start: 65535) == nil)
    #expect(RegisterPreview(registers: [1], start: -1) == nil)
}

@MainActor @Test func registerPreviewKeepsTrendSample() throws {
    var tr = ModbusTrend(addresses: [0, 1])
    tr.record(Date(), regs: [0x8000, 0, 0, 0], rows: nil)
    let p = try #require(RegisterPreview(registers: tr.reads[0].regs ?? [], start: 0))
    tr.record(Date(), regs: [1, 2, 3, 4], rows: nil)
    p.wide = true
    #expect(p.comparisons[0].signed == String(Int64.min))
    p.select(1)
    #expect(tr.reads[0].regs == [0x8000, 0, 0, 0])
    #expect(tr.reads[1].regs == [1, 2, 3, 4])
}
