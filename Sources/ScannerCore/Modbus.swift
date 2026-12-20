import Darwin
import Foundation

public enum ModbusTable: String, CaseIterable, Codable, Sendable {
    case coils, discreteInputs, holdingRegisters, inputRegisters

    var readFunction: UInt8 {
        switch self { case .coils: 1; case .discreteInputs: 2; case .holdingRegisters: 3; case .inputRegisters: 4 }
    }
    public var isBits: Bool { self == .coils || self == .discreteInputs }
    /// 一次最多讀幾個（Modbus 規格上限）
    public var maxRead: Int { isBits ? 2000 : 125 }
}

public enum ModbusError: LocalizedError, Equatable {
    case connect, timeout, malformed
    case exception(function: UInt8, code: UInt8)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .connect: String(localized: "無法連線到 Modbus 裝置")
        case .timeout: String(localized: "Modbus 裝置沒有回應")
        case .malformed: String(localized: "收到無法解析的 Modbus 回應")
        case .exception(_, let code): String(localized: "Modbus 例外 \(Int(code))：\(Self.exceptionName(code))")
        case .invalid(let s): s
        }
    }

    public static func exceptionName(_ code: UInt8) -> String {
        switch code {
        case 1: String(localized: "裝置不支援這個功能碼")
        case 2: String(localized: "位址不存在")
        case 3: String(localized: "數值或數量不合法")
        case 4: String(localized: "裝置內部錯誤")
        case 5: String(localized: "已接受，處理中")
        case 6: String(localized: "裝置忙碌中")
        case 8: String(localized: "記憶體同位檢查錯誤")
        case 10: String(localized: "閘道器找不到路徑")
        case 11: String(localized: "閘道器後方的裝置沒有回應")
        default: "?"
        }
    }
}

/// Modbus TCP 用戶端（阻塞式 socket；請在背景執行緒使用）。斷線或逾時後下一次請求會自動重連。
public final class ModbusClient: @unchecked Sendable {
    let host: UInt32
    let port: UInt16
    let timeout: TimeInterval
    private var fd: Int32 = -1
    private var tx = UInt16.random(in: 0...UInt16.max)
    private let lock = NSLock()

    private let gate: DeviceGate
    private let writeTicket: UUID?

    public convenience init(host: UInt32, port: UInt16 = 502, timeout: TimeInterval = 2) {
        self.init(host: host, port: port, timeout: timeout, gate: .shared, writeTicket: DeviceGate.shared.ticket)
    }

    public init(host: UInt32, port: UInt16 = 502, timeout: TimeInterval = 2, gate: DeviceGate, writeTicket: UUID?) {
        self.gate = gate
        self.writeTicket = writeTicket
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    deinit { if fd >= 0 { close(fd) } }

    // MARK: 讀取

    /// 讀 coils／discrete inputs（回傳 0/1）或 registers
    public func read(_ table: ModbusTable, unit: UInt8, start: UInt16, count: Int) throws -> [UInt16] {
        guard (1...table.maxRead).contains(count), Int(start) + count <= 65536 else {
            throw ModbusError.invalid(String(localized: "一次最多讀 \(table.maxRead) 個，且位址不能超過 65535"))
        }
        let r = try request(unit: unit, Self.readPDU(table.readFunction, start: start, count: UInt16(count)))
        guard r.count >= 2, Int(r[1]) == r.count - 2 else { throw ModbusError.malformed }
        let data = Array(r[2...])
        if table.isBits {
            guard data.count * 8 >= count else { throw ModbusError.malformed }
            return (0..<count).map { UInt16(data[$0 / 8] >> ($0 % 8) & 1) }
        }
        guard data.count == count * 2 else { throw ModbusError.malformed }
        return (0..<count).map { UInt16(data[$0 * 2]) << 8 | UInt16(data[$0 * 2 + 1]) }
    }

    /// FC 0x2B/0x0E Read Device Identification（basic：廠商、產品代碼、版本）
    public func deviceIdentification(unit: UInt8) throws -> [UInt8: String] {
        var objects: [UInt8: String] = [:]
        var next: UInt8 = 0
        for _ in 0..<8 {   // 「還有更多」最多跟 8 次，避免裝置回應錯誤時無限迴圈
            let r = try request(unit: unit, [0x2B, 0x0E, 0x01, next])
            guard r.count >= 7, r[1] == 0x0E else { throw ModbusError.malformed }
            var i = 7
            for _ in 0..<Int(r[6]) {
                guard i + 2 <= r.count, i + 2 + Int(r[i + 1]) <= r.count else { throw ModbusError.malformed }
                objects[r[i]] = String(decoding: r[(i + 2)..<(i + 2 + Int(r[i + 1]))], as: UTF8.self)
                i += 2 + Int(r[i + 1])
            }
            guard r[4] == 0xFF, r[5] != next else { break }
            next = r[5]
        }
        return objects
    }

    // MARK: 寫入

    public func writeCoil(unit: UInt8, address: UInt16, _ on: Bool) throws {
        let pdu = [0x05] + Self.be16(address) + [on ? 0xFF : 0x00, 0x00]
        guard try request(unit: unit, pdu) == pdu else { throw ModbusError.malformed }
    }

    public func writeRegister(unit: UInt8, address: UInt16, _ value: UInt16) throws {
        let pdu = [0x06] + Self.be16(address) + Self.be16(value)
        guard try request(unit: unit, pdu) == pdu else { throw ModbusError.malformed }
    }

    public func writeCoils(unit: UInt8, start: UInt16, _ values: [Bool]) throws {
        guard (1...1968).contains(values.count), Int(start) + values.count <= 65536 else {
            throw ModbusError.invalid(String(localized: "一次最多寫 1968 個 coil"))
        }
        var bytes = [UInt8](repeating: 0, count: (values.count + 7) / 8)
        for (i, v) in values.enumerated() where v { bytes[i / 8] |= 1 << (i % 8) }
        let pdu = [0x0F] + Self.be16(start) + Self.be16(UInt16(values.count)) + [UInt8(bytes.count)] + bytes
        guard try request(unit: unit, pdu) == Array(pdu[0..<5]) else { throw ModbusError.malformed }
    }

    public func writeRegisters(unit: UInt8, start: UInt16, _ values: [UInt16]) throws {
        guard (1...123).contains(values.count), Int(start) + values.count <= 65536 else {
            throw ModbusError.invalid(String(localized: "一次最多寫 123 個 register"))
        }
        let pdu = [0x10] + Self.be16(start) + Self.be16(UInt16(values.count)) + [UInt8(values.count * 2)] + values.flatMap(Self.be16)
        guard try request(unit: unit, pdu) == Array(pdu[0..<5]) else { throw ModbusError.malformed }
    }

    // MARK: Unit ID 探測

    public enum UnitStatus: Equatable, Sendable {
        case responds              // 正常回應
        case exception(UInt8)      // 有回例外，代表這個 unit 存在
        case absent                // 沒回應，或閘道器說後面沒有這台
    }

    /// 讀 holding register 0（1 個）判斷這個 unit ID 是否存在
    public func probeUnit(_ unit: UInt8) -> UnitStatus {
        do {
            _ = try read(.holdingRegisters, unit: unit, start: 0, count: 1)
            return .responds
        } catch ModbusError.exception(_, let code) {
            return code == 10 || code == 11 ? .absent : .exception(code)
        } catch {
            return .absent
        }
    }

    // MARK: 傳輸

    /// 送出一個 PDU，回傳回應 PDU（function code 起）。回應是例外時丟出 ModbusError.exception。
    public func request(unit: UInt8, _ pdu: [UInt8]) throws -> [UInt8] {
        try lock.withLock {
            guard let function = pdu.first else { throw ModbusError.malformed }
            // 僅允許本程式使用的讀取功能與裝置識別，其餘需要有效寫入授權。
            let write = !(1...4).contains(function) && !pdu.starts(with: [0x2B, 0x0E])
            try gate.check(write, ticket: writeTicket)
            try ensureConnected()
            tx &+= 1
            let frame = Self.frame(tx: tx, unit: unit, pdu: pdu)
            do {
                try gate.perform(write, ticket: writeTicket) {
                    guard send(fd, frame, frame.count, 0) == frame.count else { throw ModbusError.connect }
                }
                let header = try readExact(7)
                let len = Int(header[4]) << 8 | Int(header[5])
                guard header[2] == 0, header[3] == 0, (2...254).contains(len) else { throw ModbusError.malformed }
                let body = try readExact(len - 1)
                guard UInt16(header[0]) << 8 | UInt16(header[1]) == tx else { throw ModbusError.malformed }
                if body[0] == pdu[0] | 0x80 {
                    throw ModbusError.exception(function: pdu[0], code: body.count > 1 ? body[1] : 0)
                }
                guard body[0] == pdu[0] else { throw ModbusError.malformed }
                return body
            } catch let e as ModbusError {
                if case .exception = e {} else { disconnect() }   // 逾時或格式錯誤後串流可能錯位，重連比較安全
                throw e
            }
        }
    }

    static func frame(tx: UInt16, unit: UInt8, pdu: [UInt8]) -> [UInt8] {
        be16(tx) + [0, 0] + be16(UInt16(pdu.count + 1)) + [unit] + pdu
    }

    static func readPDU(_ fn: UInt8, start: UInt16, count: UInt16) -> [UInt8] { [fn] + be16(start) + be16(count) }

    static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }

    private func ensureConnected() throws {
        if fd >= 0 { return }
        let s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard s >= 0 else { throw ModbusError.connect }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: host.bigEndian)
        // 非阻塞 connect + poll，才能控制連線逾時
        let flags = fcntl(s, F_GETFL)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r != 0 {
            var p = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS, poll(&p, 1, Int32(timeout * 1000)) == 1,
                  getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else {
                close(s)
                throw ModbusError.connect
            }
        }
        _ = fcntl(s, F_SETFL, flags)
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        fd = s
    }

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    private func readExact(_ n: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = out.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, n - got, 0) }
            if r <= 0 { throw r == 0 ? ModbusError.connect : ModbusError.timeout }
            got += r
        }
        return out
    }
}

// MARK: - 掃描時的裝置辨識

extension NetScan {
    /// 對 502 port 有開的主機讀裝置識別：依序試 unit 255、1、0（不同廠牌慣例不同）
    static func modbusBanner(_ ip: UInt32, timeout: TimeInterval, port: UInt16 = 502) async -> String? {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let client = ModbusClient(host: ip, port: port, timeout: timeout)
                for unit: UInt8 in [255, 1, 0] {
                    if let ids = try? client.deviceIdentification(unit: unit), !ids.isEmpty {
                        let text = [ids[0], ids[1], ids[2]].compactMap { $0 }.joined(separator: " ")
                        return c.resume(returning: text.isEmpty ? "Modbus" : text)
                    }
                    if client.probeUnit(unit) != .absent { return c.resume(returning: "Modbus") }
                }
                c.resume(returning: nil)
            }
        }
    }
}

// MARK: - 數值格式

public enum ModbusFormat: String, CaseIterable, Sendable {
    case uint16 = "UInt16", int16 = "Int16", hex = "Hex", uint32 = "UInt32", int32 = "Int32", float32 = "Float32"

    public var is32Bit: Bool { self == .uint32 || self == .int32 || self == .float32 }

    public struct Row: Identifiable, Hashable, Sendable {
        public let address: Int
        public let raw: String
        public let value: String
        public var id: Int { address }
    }

    /// 把 registers 轉成顯示用的列；32 位元格式每 2 個 register 一列，wordSwap = 低位 word 在前（CDAB）
    public func rows(_ regs: [UInt16], start: Int, wordSwap: Bool) -> [Row] {
        guard is32Bit else {
            return regs.enumerated().map { i, r in
                let v: String = switch self {
                case .int16: String(Int16(bitPattern: r))
                case .hex: String(format: "0x%04X", r)
                default: String(r)
                }
                return Row(address: start + i, raw: String(format: "%04X", r), value: v)
            }
        }
        return stride(from: 0, to: regs.count - 1, by: 2).map { i in
            let hi = wordSwap ? regs[i + 1] : regs[i], lo = wordSwap ? regs[i] : regs[i + 1]
            let u = UInt32(hi) << 16 | UInt32(lo)
            let v: String = switch self {
            case .int32: String(Int32(bitPattern: u))
            case .float32: String(Float(bitPattern: u))
            default: String(u)
            }
            return Row(address: start + i, raw: String(format: "%04X %04X", regs[i], regs[i + 1]), value: v)
        }
    }

    /// 解析使用者輸入的寫入值：逗號或空白分隔；可用 0x 十六進位與負數（Int16）。coil 只接受 0/1。
    public static func parseValues(_ text: String, coils: Bool) throws -> [UInt16] {
        let parts = text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { throw ModbusError.invalid(String(localized: "請輸入要寫入的值")) }
        return try parts.map { p in
            let v: Int?
            if p.lowercased().hasPrefix("0x") { v = Int(p.dropFirst(2), radix: 16) } else { v = Int(p) }
            guard let v, coils ? (v == 0 || v == 1) : (-32768...65535).contains(v) else {
                throw ModbusError.invalid(coils ? String(localized: "coil 只能是 0 或 1：\(p)")
                                                : String(localized: "register 值要在 -32768～65535：\(p)"))
            }
            return UInt16(truncatingIfNeeded: v)
        }
    }

    /// 解析 unit ID 範圍，例如 "1-10, 247"；範圍 0～255
    public static func parseUnits(_ text: String) throws -> [UInt8] {
        var out: [UInt8] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let b = part.split(separator: "-", omittingEmptySubsequences: false).map { UInt8($0) }
            guard (1...2).contains(b.count), let lo = b[0], let hi = b[b.count - 1], lo <= hi else {
                throw ModbusError.invalid(String(localized: "unit ID 要在 0～255：\(String(part))"))
            }
            out += Array(lo...hi)
        }
        guard !out.isEmpty else { throw ModbusError.invalid(String(localized: "請輸入 unit ID")) }
        var seen = Set<UInt8>()
        return out.filter { seen.insert($0).inserted }
    }
}

// MARK: - 輪詢趨勢

/// Modbus 輪詢的取樣：每次讀取記一筆（失敗記 nil），每個位址一條數列
public struct ModbusTrend: Sendable {
    public struct Read: Sendable {
        public let t: Date
        public let status: PollStatus
        public let regs: [UInt16]?   // nil = 這次讀取失敗
        public let values: [Double]? // 依讀取當下的格式換算，畫圖用
    }

    public static let keep = 10_000

    public let addresses: [Int]
    // The first decoded point may skip part of a multi-register point at the left edge.
    private var rawSlices: [Range<Int>?] = []
    private var registerStart: Int?

    private mutating func mapRaw(_ rows: [ModbusFormat.Row]) {
        guard let start = registerStart, (0...65535).contains(start) else { return }
        rawSlices = rows.map { row in
            let width = row.raw.split(separator: " ").count
            guard row.address >= start, row.address <= 65535, [1,2,4].contains(width) else { return nil }
            let offset = row.address - start
            return offset..<(offset+width)
        }
    }

    public func registers(_ index: Int, from read: Read) -> [UInt16]? {
        guard source?.table.isBits == false, rawSlices.indices.contains(index), let range = rawSlices[index],
              let regs = read.regs, range.upperBound <= regs.count else { return nil }
        return Array(regs[range])
    }
    public private(set) var reads: [Read] = []
    public private(set) var total = 0
    public private(set) var failures = 0

    public let source: Source?
    public init(addresses: [Int], source: Source? = nil, registerStart: Int? = nil) {
        self.registerStart = registerStart
        self.addresses = addresses
        self.source = source
    }

    public func reformatted(format: ModbusFormat, wordSwap: Bool, start: Int, labels: [Int: ModbusLabel]) -> Self {
        guard let first = reads.compactMap(\.regs).first else { return self }
        func decode(_ regs: [UInt16]) -> [ModbusFormat.Row] {
            format.pointRows(regs, start: start, wordSwap: wordSwap, labels: labels)
        }
        var result = Self(addresses: decode(first).map(\.address), source: source, registerStart: start)
        result.mapRaw(decode(first))
        result.reads = reads.map { read in
            Read(t: read.t, status: read.status, regs: read.regs, values: read.regs.map { decode($0).map { Self.number($0) ?? .nan } })
        }
        result.total = total
        result.failures = failures
        return result
    }

    /// rows 的數值：十進位格式直接解析，Hex 用原始值
    public static func number(_ row: ModbusFormat.Row) -> Double? {
        if let value = Double(row.value) { return value.isFinite ? value : nil }
        return UInt32(row.raw.replacingOccurrences(of: " ", with: ""), radix: 16).map(Double.init)
    }

    public mutating func record(_ t: Date, regs: [UInt16]?, rows: [ModbusFormat.Row]?, error: ModbusError = .malformed) {
        if rawSlices.isEmpty, let rows, regs != nil { mapRaw(rows) }
        total += 1
        let status: PollStatus
        if regs == nil {
            failures += 1
            status = PollStatus(error)
        } else {
            status = reads.last?.status.failed == true ? .recovered : .connected
        }
        append(Read(t: t, status: status, regs: regs, values: regs == nil ? nil : rows?.map { Self.number($0) ?? .nan }))
    }

    public mutating func pause(at time: Date) {
        guard reads.last?.status != .paused else { return }
        append(Read(t: time, status: .paused, regs: nil, values: nil))
    }

    private mutating func append(_ read: Read) {
        reads.append(read)
        // ponytail: 超過上限丟最舊的；陣列 removeFirst 在一萬筆內夠快
        if reads.count > Self.keep { reads.removeFirst(reads.count - Self.keep) }
    }

    /// 某個位址（第 index 個）在 since 之後的值；讀取失敗為 nil
    public func series(_ index: Int, since: Date) -> [(t: Date, v: Double?)] {
        reads.filter { $0.t >= since }.map { r in
            (r.t, r.values.flatMap { index < $0.count && !$0[index].isNaN ? $0[index] : nil })
        }
    }

    public struct Stats: Equatable, Sendable {
        public let min: Double, max: Double, avg: Double, first: Double, last: Double
    }

    public func stats(_ index: Int, since: Date) -> Stats? {
        Self.stats(series(index, since: since).compactMap(\.v))
    }

    public static func stats(_ v: [Double]) -> Stats? {
        guard let first = v.first, let last = v.last else { return nil }
        return Stats(min: v.min()!, max: v.max()!, avg: v.reduce(0, +) / Double(v.count), first: first, last: last)
    }

    /// CSV：每次讀取、每個位址一列；失敗的那次每個位址各一列空值。
    /// 欄位：時間、位址、原始值、值、名稱、換算值（沒有標籤的位址後兩欄留空）
    public func csvRows(format: ModbusFormat, wordSwap: Bool, start: Int, labels: [Int: ModbusLabel] = [:]) -> [[String]] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return reads.flatMap { r -> [[String]] in
            let t = iso.string(from: r.t)
            guard let regs = r.regs else { return addresses.map { [t, String($0), "", "", labels[$0]?.name ?? "", ""] } }
            return format.pointRows(regs, start: start, wordSwap: wordSwap, labels: labels).map { row in
                let l = labels[row.address]
                let scaled = l.flatMap { l in Self.number(row).map { l.plain($0) } } ?? ""
                return [t, String(row.address), row.raw, row.value, l?.name ?? "", scaled]
            }
        }
    }
}

// MARK: - 位址標籤

/// 位址的名稱與換算：值 ＝ 原始值 × 倍率 ＋ 偏移
public struct ModbusLabel: Codable, Equatable, Sendable {
    public var name: String
    public var scale: Double
    public var offset: Double
    public var unit: String
    public var encoding: PointEncoding?

    public init(name: String, scale: Double = 1, offset: Double = 0, unit: String = "") {
        self.name = name
        self.scale = scale
        self.offset = offset
        self.unit = unit
    }

    public func apply(_ raw: Double) -> Double { raw * scale + offset }

    /// 小數位數跟著倍率與偏移走：×0.1 顯示 1 位、×0.01 顯示 2 位
    public var decimals: Int { max(Self.fractionDigits(scale), Self.fractionDigits(offset)) }

    static func fractionDigits(_ x: Double) -> Int {
        // ponytail: 用 Swift 的最短十進位表示數小數位；科學記號（很小的倍率）直接給 6 位
        let s = String(x)
        if s.contains("e") { return 6 }
        guard let dot = s.firstIndex(of: ".") else { return 0 }
        let frac = s[s.index(after: dot)...]
        return frac == "0" ? 0 : min(frac.count, 6)
    }

    /// 換算後的數字，依目前語系加千分位（不含單位）
    public func format(_ raw: Double) -> String {
        display(apply(raw))
    }

    public func display(_ scaled: Double) -> String {
        guard scaled.isFinite else { return "—" }
        let maximum = encoding?.type.hasPrefix("Float") == true ? 9 : decimals
        return scaled.formatted(.number.precision(.fractionLength(decimals...maximum)))
    }

    /// 給 CSV 用：不加千分位、小數點固定是「.」
    public func plain(_ raw: Double) -> String {
        let value = apply(raw)
        guard value.isFinite else { return "" }
        if encoding?.type.hasPrefix("Float") == true { return String(value) }
        return String(format: "%.\(decimals)f", value)
    }

    /// 設定欄四個欄位的文字；全部留白代表沒有標籤（回傳 nil）
    public static func parse(name: String, scale: String, offset: String, unit: String) throws -> ModbusLabel? {
        let t = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        let (n, sc, of, u) = (t(name), t(scale), t(offset), t(unit))
        if n.isEmpty && sc.isEmpty && of.isEmpty && u.isEmpty { return nil }
        guard let scaleV = sc.isEmpty ? 1 : Double(sc), scaleV.isFinite else {
            throw ModbusError.invalid(String(localized: "倍率要是數字，例如 0.1"))
        }
        guard let offsetV = of.isEmpty ? 0 : Double(of), offsetV.isFinite else {
            throw ModbusError.invalid(String(localized: "偏移要是數字，例如 -40"))
        }
        return ModbusLabel(name: n, scale: scaleV, offset: offsetV, unit: u)
    }
}

/// 標籤依「主機 + Unit ID + 資料表」存在 UserDefaults；主機 key 跟最愛一樣（MAC，沒有 MAC 用 ip:）
public enum ModbusLabels {
    static func key(host: String, unit: UInt8, table: ModbusTable) -> String {
        "modbusLabels.\(host).\(unit).\(table.rawValue)"
    }

    public static func load(host: String, unit: UInt8, table: ModbusTable, defaults: UserDefaults = .standard) -> [Int: ModbusLabel] {
        guard let data = defaults.data(forKey: key(host: host, unit: unit, table: table)),
              let m = try? JSONDecoder().decode([String: ModbusLabel].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: m.compactMap { k, v in Int(k).map { ($0, v) } })
    }

    public static func save(_ labels: [Int: ModbusLabel], host: String, unit: UInt8, table: ModbusTable, defaults: UserDefaults = .standard) {
        let k = key(host: host, unit: unit, table: table)
        guard !labels.isEmpty else { return defaults.removeObject(forKey: k) }
        let m = Dictionary(uniqueKeysWithValues: labels.map { (String($0.key), $0.value) })
        defaults.set(try? JSONEncoder().encode(m), forKey: k)
    }
}
