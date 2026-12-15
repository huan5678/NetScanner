import Foundation
import Testing
@testable import ScannerCore

@MainActor private func withCatalog(_ test: (SiteCatalog, UserDefaults) throws -> Void) throws {
    let key = "SitePolicyTests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: key))
    defer { defaults.removePersistentDomain(forName: key) }
    try test(SiteCatalog(defaults: defaults), defaults)
}

@MainActor @Test func policyRestrictsDeviceRequests() throws {
    try withCatalog { catalog, _ in
        let p = catalog.policy
        let server = try FakeModbusServer()
        @MainActor func client() -> ModbusClient {
            ModbusClient(host: 0x7f000001, port: server.port, gate: p.gate, writeTicket: p.gate.ticket)
        }
        let pending = client()
        p.set(.readOnly)
        let read = client()
        for _ in 0..<3 {
            #expect(try read.read(.holdingRegisters, unit: 1, start: 0, count: 2) == [0, 10])
        }
        #expect(throws: ModbusError.self) { try pending.writeRegister(unit: 1, address: 0, 1) }
        #expect(throws: ModbusError.self) { try read.writeCoil(unit: 1, address: 0, true) }
        #expect(throws: ModbusError.self) { try read.writeCoils(unit: 1, start: 0, [true, false]) }
        #expect(throws: ModbusError.self) { try read.writeRegisters(unit: 1, start: 0, [1, 2]) }
        #expect(server.functions == [3, 3, 3])
        p.set(.offline)
        p.grant()
        #expect(!p.online && !p.canWrite)
        #expect(throws: ModbusError.self) { try read.read(.holdingRegisters, unit: 1, start: 0, count: 1) }
        #expect(throws: ModbusError.self) { try pending.writeRegister(unit: 1, address: 0, 1) }
        #expect(server.functions == [3, 3, 3])
        p.set(.normal)
        #expect(throws: ModbusError.self) { try pending.writeRegister(unit: 1, address: 0, 1) }
        try client().writeRegister(unit: 1, address: 0, 3)
        #expect(server.functions == [3, 3, 3, 6])
    }
}

@MainActor @Test func policySeparatesSitesAndNeverPersistsGrants() throws {
    try withCatalog { catalog, defaults in
        let first = catalog.policy
        #expect(first.mode == .normal)
        try catalog.save(Site(id: "b", name: "B"))
        first.set(.readOnly)
        first.grant()
        let ticket = try #require(first.gate.ticket)
        #expect(first.temporary && first.canWrite)
        let restarted = SiteCatalog(defaults: defaults)
        #expect(restarted.policy.mode == .readOnly && !restarted.policy.canWrite)
        catalog.activate("b")
        #expect(!first.canWrite && !first.temporary)
        #expect(catalog.policy.mode == .normal && catalog.policy.entries.isEmpty)
        #expect(throws: ModbusError.self) { try catalog.policy.gate.check(true, ticket: ticket) }
        catalog.policy.set(.offline)
        catalog.activate(Site.legacyID)
        let restored = catalog.policy
        #expect(restored.mode == .readOnly && !restored.canWrite)
        #expect(restored.entries.map(\.action) == [.revoke, .grant, .readOnly])
        restored.grant()
        #expect(throws: ModbusError.self) { try restored.gate.check(true, ticket: ticket) }
        restored.revoke()
        #expect(!restored.canWrite)
        for _ in 0..<120 { restored.record(.single, .denied) }
        let data = try #require(defaults.data(forKey: "policy.log"))
        let log = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(log.count == 100)
        #expect(log.allSatisfy { Set($0.keys) == ["time", "site", "action", "result"] })
    }
}

@Test func policyExpiresBetweenConfirmationAndSend() throws {
    final class Clock: @unchecked Sendable {
        let lock = NSLock()
        private var instant = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { instant } }
        func advance() { lock.withLock { instant += .seconds(300) } }
    }
    let clock = Clock()
    let gate = DeviceGate { clock.now }
    gate.configure(.readOnly, until: clock.now + .seconds(300))
    let ticket = try #require(gate.ticket)
    try gate.check(true, ticket: ticket)
    clock.advance()
    #expect(gate.ticket == nil)
    #expect(throws: ModbusError.self) { try gate.perform(true, ticket: ticket) { Issue.record("expired write") } }
    try gate.check(false, ticket: nil)
}
