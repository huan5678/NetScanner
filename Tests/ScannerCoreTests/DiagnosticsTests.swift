import Foundation
import Testing
@testable import ScannerCore

private func plan() -> DiagnosticList {
    var list = DiagnosticList()
    list.name = "Plant A"
    list.offline = false
    list.target = "192.168.1.41"
    list.port = "443"
    list.dns = "hmi.plant.test"
    return list
}

@Test func diagnosticEvidenceSeparatesDefaultAndObserved() {
    var d = DiagnosticEvidence()
    let lan = DiagnosticInterface("en5","192.168.1.36","USB")
    d.interfaces = [lan, .init("en0","10.0.0.5","Wi-Fi")]
    d.gateways = ["en0 · 10.0.0.1"]
    #expect(d.path == .unknown)
    d.routeDevice = "en5"
    #expect(d.path == .estimated("en5"))
    d.interfaces.append(.init("utun4","172.20.0.6","VPN"))
    #expect(d.path == .unknown)
    d.source = lan.ip
    #expect(d.path == .observed(lan))
    d.interfaces.append(.init("en8",lan.ip,"Bridge"))
    #expect(d.path == .unknown)
}

@Test func diagnosticFailures() {
    let list = plan()
    var d = DiagnosticEvidence()
    d.tableAvailable = true
    d.resolved = []
    d.service = .passed
    #expect(d.outcome(.gateway, list).0 == .failed)
    #expect(d.outcome(.dns, list).0 == .failed)
    #expect(d.outcome(.service, list).0 == .passed)
    d.resolved = [list.target]
    d.service = .failed
    #expect(d.outcome(.dns, list).0 == .passed)
    #expect(d.outcome(.service, list).0 == .failed)
    #expect(d.outcome(.latency, list).0 == .timeout)
    d.latency = 20
    #expect(d.outcome(.latency, list).0 == .passed)
    d.latency = 20.01
    #expect(d.outcome(.latency, list).0 == .failed)
}

@Test func diagnosticTargetsAreExplicit() {
    var list = plan()
    #expect(list.valid)
    for ip in ["1.2.3.4/24", "a.test", "1.2.3.4-9", "0.0.0.0", "255.255.255.255", "192.168.01.10"] {
        list.target = ip
        #expect(!list.valid)
    }
    list = plan()
    list.port = "65536"
    #expect(!list.valid)
    list.port = "0"
    #expect(!list.valid)
    list.port = ""
    list.dns = "https://example.test"
    #expect(!list.valid)
}

@Test @MainActor func diagnosticOfflineAndIsolation() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = Site(name: "A")
    let m = Diagnostics(site: site, defaults: defaults)
    m.start { check, _, data in
        #expect(check == .local)
        return data
    }
    while m.active != nil { await Task.yield() }
    #expect(m.records.count == 6)
    #expect(m.records.first { $0.id == .gateway }?.status == .skipped)
    #expect(m.records.first { $0.id == .service }?.status == .unset)
    let list = plan()
    m.select(list)
    #expect(Diagnostics(site: site, defaults: defaults).selected == list)
    #expect(Diagnostics(site: Site(name: "B"), defaults: defaults).selected.target.isEmpty)
}

@Test @MainActor func diagnosticCancellationRejectsLateResults() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = Diagnostics(site: Site(name: "A"), defaults: defaults)
    model.select(plan())
    let (stream, signal) = AsyncStream<Void>.makeStream()
    model.start { _, _, _ in
        signal.yield(())
        try? await Task.sleep(for: .seconds(1))
        var old = DiagnosticEvidence()
        old.gateways = ["stale"]
        return old
    }
    for await _ in stream { break }
    model.cancel()
    #expect(model.records.count == 6 && model.records.allSatisfy { $0.status == .cancelled })
    model.select(model.lists.last!)
    model.start { _, _, data in data }
    while model.active != nil { await Task.yield() }
    #expect(model.evidence.gateways.isEmpty)
    #expect(model.records.count == 6)
}

@Test func diagnosticLocalOnly() async {
    var list = plan()
    list.dns = "localhost"
    list.target = "127.0.0.1"
    let dns = await DiagnosticProbe.run(.dns, list, .init())
    #expect(dns.resolved?.contains("127.0.0.1") == true)
    let ping = await DiagnosticProbe.run(.latency, list, dns)
    #expect(ping.latency != nil)
    let path = await DiagnosticProbe.run(.route, list, ping)
    #expect(path.routeDevice == "lo0")
}

@Test @MainActor func diagnosticOnlyServiceFailsAndReport() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = Site(name: "=site")
    let model = Diagnostics(site: site, defaults: defaults)
    model.select(plan())
    model.start { _, list, _ in
        var d = DiagnosticEvidence()
        d.interfaces = [.init("en5","192.168.1.36","USB")]
        d.tableAvailable = true
        d.gateways = ["en5 · 192.168.1.1"]
        d.resolved = [list.target]
        d.routeDevice = "en5"
        d.latency = 2
        d.service = .failed
        return d
    }
    while model.active != nil { await Task.yield() }
    #expect(model.records.filter { $0.status != .passed }.map(\.id) == [.service])
    let rows = model.csvRows(site: site)
    #expect(rows.count == 6)
    #expect(rows.allSatisfy { $0.count == Diagnostics.csvHeader.count && $0[0] == "'=site" })
    #expect(rows.contains { $0[5].contains("TCP 443") && $0[8] == DiagnosticCheck.service.suggestion })
}
