import Foundation

/// 固定長度 little-endian 紀錄，8 bytes 送出時間與 4 bytes 毫秒延遲（-1 代表逾時）。
/// 一個區塊只保存一種取樣間隔。完整區塊寫一次，避免每 20 秒重寫所有歷史。
struct SampleBlock: Codable, Sendable {
    private(set) var id = UUID()
    let start: Date
    let interval: Double
    private(set) var last: Date
    var bytes = Data()
    static let size = 12
    static let capacity = 4096 * size

    init(start: Date, interval: Double) {
        self.start = start
        self.last = start
        self.interval = interval
    }

    func canAppend(_ time: Date, _ period: Double) -> Bool {
        bytes.count < Self.capacity && period == interval && time > last
    }

    mutating func append(_ s: PingSample) {
        last = s.t
        withUnsafeBytes(of: s.t.timeIntervalSinceReferenceDate.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: Float(s.rtt ?? -1).bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
    }

    func visit(from start: Date, to end: Date, _ body: (Date, Double?) -> Void) {
        guard last >= start, self.start < end else { return }
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in stride(from: 0, to: raw.count - Self.size + 1, by: Self.size) {
                let bits = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self))
                let t = Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits))
                if t >= end { break }
                guard t >= start else { continue }
                let rtt = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i+8, as: UInt32.self)))
                body(t, rtt < 0 ? nil : Double(rtt))
            }
        }
    }

    func trimmed(before cutoff: Date) -> Self {
        var result = Self(start: cutoff, interval: interval)
        visit(from: cutoff, to: .distantFuture) { t, rtt in result.append(.init(t: t, rtt: rtt)) }
        return result
    }
}

extension QualityHistory {
    private static func directory(_ url: URL) -> URL { url.appendingPathExtension("samples") }

    public static func load(from url: URL) throws -> Self {
        var history = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let folder = directory(url)
        for (ip, list) in history.blocks ?? [:] {
            for (i, block) in list.enumerated() {
                guard block.interval.isFinite, block.interval > 0 else { throw CocoaError(.fileReadCorruptFile) }
                if block.bytes.isEmpty {
                    let data = try Data(contentsOf: folder.appendingPathComponent(block.id.uuidString), options: .mappedIfSafe)
                    guard data.count == SampleBlock.capacity else { throw CocoaError(.fileReadCorruptFile) }
                    history.blocks?[ip]?[i].bytes = data
                } else if block.bytes.count % SampleBlock.size != 0 { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        return history
    }

    public func save(to url: URL) throws {
        let folder = Self.directory(url)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = try fm.contentsOfDirectory(atPath: folder.path).filter { UUID(uuidString: $0) != nil }
        var obsolete = Set(existing)
        var manifest = self
        for (ip, list) in blocks ?? [:] {
            for (i, block) in list.enumerated() where block.bytes.count == SampleBlock.capacity {
                let name = block.id.uuidString
                if obsolete.remove(name) == nil {
                    try block.bytes.write(to: folder.appendingPathComponent(name), options: .atomic)
                }
                manifest.blocks?[ip]?[i].bytes = Data()
            }
        }
        try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
        for name in obsolete { try fm.removeItem(at: folder.appendingPathComponent(name)) }
    }
}
