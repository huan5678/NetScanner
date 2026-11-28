import Foundation
import Testing
@testable import ScannerCore

private let acmeMIB = """
ACME-PLC-MIB DEFINITIONS ::= BEGIN
IMPORTS enterprises, OBJECT-TYPE, Integer32 FROM SNMPv2-SMI   -- comment with ::= { inside }
        TEXTUAL-CONVENTION FROM SNMPv2-TC;

PumpState ::= TEXTUAL-CONVENTION
    STATUS current
    DESCRIPTION "State of a pump."
    SYNTAX INTEGER { stopped(0), running(1), fault(2) }

acme OBJECT IDENTIFIER ::= { enterprises 99999 }
acmePlc OBJECT IDENTIFIER ::= { acme 1 }

acmeTemperature OBJECT-TYPE
    SYNTAX Integer32
    MAX-ACCESS read-only
    STATUS current
    DESCRIPTION "Tank temperature
                 in tenths of a degree -- not a comment."
    ::= { acmePlc 1 }

acmeMode OBJECT-TYPE
    SYNTAX INTEGER { manual(1), auto(2) }
    MAX-ACCESS read-write
    STATUS current
    DESCRIPTION "Operating mode."
    ::= { acmePlc 2 }

acmePump OBJECT-TYPE
    SYNTAX PumpState
    MAX-ACCESS read-only
    STATUS current
    DESCRIPTION "Main pump."
    ::= { acmePlc 3 }
END
"""

@Test func mibResolvesNamesEnumsAndDescriptions() throws {
    let index = MIBIndex.build([("ACME-PLC-MIB.mib", acmeMIB)])
    #expect(index.unresolved == 0)
    #expect(index.modules == [.init(name: "ACME-PLC-MIB", file: "ACME-PLC-MIB.mib", objects: 5)])

    let temp = try #require(OID("1.3.6.1.4.1.99999.1.1.0"))
    #expect(index.name(for: temp) == "acmeTemperature.0")
    #expect(index.description(for: temp) == "Tank temperature in tenths of a degree -- not a comment.")
    #expect(index.display(.integer(215), for: temp) == "215")

    // INTEGER 列舉寫在 OBJECT-TYPE 裡，或來自 TEXTUAL-CONVENTION
    #expect(index.display(.integer(2), for: try #require(OID("1.3.6.1.4.1.99999.1.2.0"))) == "auto (2)")
    #expect(index.display(.integer(2), for: try #require(OID("1.3.6.1.4.1.99999.1.3.0"))) == "fault (2)")

    // 沒定義的退回內建 MIB-II 名稱
    #expect(index.name(for: try #require(OID("1.3.6.1.2.1.1.5.0"))) == "sysName.0")
}

@Test func mibWithMissingParentIsReportedNotGuessed() {
    let orphan = "X-MIB DEFINITIONS ::= BEGIN\nfoo OBJECT IDENTIFIER ::= { notLoadedAnywhere 7 }\nEND"
    let index = MIBIndex.build([("x.mib", orphan)])
    #expect(index.unresolved == 1)
    #expect(index.isEmpty)
}

/// macOS 內建 net-snmp 的 MIB 檔：真實世界的寫法，檔案之間互相 IMPORTS
@Test func mibParsesSystemNetSNMPFiles() throws {
    let dir = URL(fileURLWithPath: "/usr/share/snmp/mibs")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    try #require(names.contains("IF-MIB.txt"), "這台機器沒有 /usr/share/snmp/mibs")
    let files = try names.filter { $0.hasSuffix(".txt") }.map { ($0, try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)) }
    let index = MIBIndex.build(files)

    let oper = try #require(OID("1.3.6.1.2.1.2.2.1.8.3"))
    #expect(index.name(for: oper) == "ifOperStatus.3")
    #expect(index.display(.integer(1), for: oper) == "up (1)")
    #expect(index.display(.integer(2), for: oper) == "down (2)")
    #expect(index.name(for: try #require(OID("1.3.6.1.2.1.31.1.1.1.18.1"))) == "ifAlias.1")
    #expect(index.name(for: try #require(OID("1.3.6.1.2.1.25.2.3.1.6.1"))) == "hrStorageUsed.1")
    #expect(index.description(for: oper)?.hasPrefix("The current operational state") == true)
    // 這 63 個檔案彼此的 IMPORTS 都齊全：約 2,700 個定義全部要能定位
    #expect(index.modules.reduce(0) { $0 + $1.objects } > 2500)
    #expect(index.unresolved == 0)
}
