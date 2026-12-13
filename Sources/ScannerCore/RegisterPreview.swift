import Foundation
import Observation

/// 凍結一筆成功讀取的資料。預覽游標與手冊編號不回寫通訊設定。
@MainActor @Observable public final class RegisterPreview {
    public struct Comparison: Identifiable {
        public let id: String
        public let hex: String
        public let floating: String
        public let signed: String
        public let unsigned: String
    }

    public let registers: [UInt16]
    public let start: Int
    public private(set) var address: Int
    public var oneBased = true
    public var wide = false

    public init?(registers: [UInt16], start: Int, selected: Int? = nil) {
        guard !registers.isEmpty, (0...65535).contains(start), registers.count <= 65536 - start else { return nil }
        self.registers = registers
        self.start = start
        address = selected.flatMap { (start..<(start + registers.count)).contains($0) ? $0 : nil } ?? start
    }

    public var last: Int { start + registers.count - 1 }
    public var manualNumber: Int { address + (oneBased ? 1 : 0) }
    public func select(_ target: Int) {
        if (start...last).contains(target) { address = target }
    }

    public var word: UInt16 { registers[address - start] }
    public var required: Int { wide ? 4 : 2 }
    private var words: ArraySlice<UInt16> { registers.dropFirst(address - start).prefix(required) }
    public var raw: String { Self.hex(words) }

    private static func hex(_ words: some Sequence<UInt16>) -> String {
        words.map { String(format: "%04X", $0) }.joined(separator: " ")
    }

    public var comparisons: [Comparison] {
        let source = words
        guard source.count == required else { return [] }
        // 第一個字母是原始第一個暫存器的高位 byte。64 位元反轉的是四個 word 的順序。
        return (0..<4).map { index in
            let reverse = index >= 2
            let swap = index % 2 == 1
            let ordered = reverse ? Array(source.reversed()) : Array(source)
            let values = swap ? ordered.map(\.byteSwapped) : ordered
            let bits = values.reduce(UInt64(0)) { ($0 << 16) | UInt64($1) }
            let names = wide ? ["ABCDEFGH", "BADCFEHG", "GHEFCDAB", "HGFEDCBA"] : ["ABCD", "BADC", "CDAB", "DCBA"]
            return Comparison(id: names[index], hex: Self.hex(values),
                              floating: wide ? String(Double(bitPattern: bits)) : String(Float(bitPattern: UInt32(bits))),
                              signed: wide ? String(Int64(bitPattern: bits)) : String(Int32(bitPattern: UInt32(bits))),
                              unsigned: String(bits))
        }
    }
}
