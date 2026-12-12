import Testing
@testable import ScannerCore

@Test func parsesCommands() throws {
    let base = "192.168.1.0/24"
    #expect(try Command.parse("", base: base) == .scan(nil))
    #expect(try Command.parse("scan", base: base) == .scan(nil))
    #expect(try Command.parse("SCAN 10.0.0.0/24", base: base) == .scan("10.0.0.0/24"))
    #expect(try Command.parse("10.0.0.1-20", base: base) == .scan("10.0.0.1-20"))
    #expect(try Command.parse("ports 22,80-90", base: base) == .ports("22,80-90"))
    #expect(try Command.parse("ports", base: base) == .ports(""))
    #expect(try Command.parse("stop", base: base) == .stop)
    #expect(try Command.parse("open .10", base: base) == .open(ip: "192.168.1.10", tool: nil))
    #expect(try Command.parse(".10", base: base) == .open(ip: "192.168.1.10", tool: nil))
    #expect(try Command.parse("snmp 10.1.2.3", base: base) == .open(ip: "10.1.2.3", tool: .snmp))
    #expect(try Command.parse("modbus .21", base: base) == .open(ip: "192.168.1.21", tool: .modbus))
    #expect(try Command.parse("trace 10.20.5.40", base: base) == .open(ip: "10.20.5.40", tool: .trace))
    #expect(try Command.parse("traffic .2", base: base) == .open(ip: "192.168.1.2", tool: .traffic))
    #expect(try Command.parse("port .5", base: base) == .open(ip: "192.168.1.5", tool: .ports))
    #expect(try Command.parse("ping .40", base: base) == .ping("192.168.1.40"))
    #expect(try Command.parse("wake .20", base: base) == .wake("192.168.1.20"))
    #expect(try Command.parse("wake aa-bb-cc-dd-ee-0f", base: base) == .wake("AA:BB:CC:DD:EE:0F"))
    #expect(throws: Command.ParseError.missingTarget("wake")) { try Command.parse("wake", base: base) }
    #expect(try Command.parse("nas", base: base) == .filter("nas"))
    #expect(try Command.parse("22", base: base) == .filter("22"))
    #expect(throws: Command.ParseError.missingTarget("snmp")) { try Command.parse("snmp", base: base) }
    #expect(throws: Command.ParseError.badTarget(".300")) { try Command.parse("open .300", base: base) }
    #expect(throws: Command.ParseError.badTarget(".10")) { try Command.parse("open .10", base: "not a range") }
}
