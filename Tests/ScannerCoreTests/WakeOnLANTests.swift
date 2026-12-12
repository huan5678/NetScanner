import Testing
@testable import ScannerCore

@Test func wakePacketIsSixFFsThenSixteenMACs() throws {
    let p = try WakeOnLAN.packet(mac: "aa-bb-cc-dd-ee-01")
    #expect(p.count == 102)
    #expect(p.prefix(6).allSatisfy { $0 == 0xFF })
    let mac: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0x01]
    for i in 0..<16 { #expect(Array(p[6 + i * 6 ..< 12 + i * 6]) == mac) }
    #expect(try WakeOnLAN.packet(mac: "AA:BB:CC:DD:EE:01") == p)
    #expect(throws: WakeOnLAN.WakeError.badMAC("aa:bb:cc")) { try WakeOnLAN.packet(mac: "aa:bb:cc") }
}
