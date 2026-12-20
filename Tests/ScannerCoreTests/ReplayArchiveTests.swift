import CryptoKit
import Foundation
import Testing
@testable import ScannerCore

private func at(_ i: Int) -> Date { Date(timeIntervalSince1970: Double(100+i)) }
private let replaySite = Site(id: "QA", name: "Private Factory")
private let span = DateInterval(start: at(0), end: at(60))
private func fixture() throws -> ReplayInput {
    var h = ScanHost(ipValue: IPv4.parse("192.0.2.5")!)
    h.name = "Motor-Secret"
    h.mac = "10:11:12:13:14:15"
    h.ports = [OpenPort(port: 999, transport: .tcp, service: "EXCLUDED", banner: "password=EXCLUDED")]
    var history = QualityHistory()
    history.route("en5 · 192.0.2.1", at: at(2))
    history.note("EXCLUDED", at: at(3), ip: h.ipValue)
    history.record(h.ipValue, sample: .init(t: at(1), rtt: 0), state: .ok, interval: 1)
    history.record(h.ipValue, sample: .init(t: at(5), rtt: nil), state: .warn, interval: 1)
    let snap = ScanSnapshot(siteID: replaySite.id, name: "EXCLUDED", time: at(12), targets: [h.ipValue], ports: [], observed: [SnapshotHost(h)])
    let evidence = ReportEvidence(siteID: replaySite.id, kind: .modbus, source: h.ip, time: at(10),
                                  readings: [.init("Motor-Secret", value: 22.5, unit: "°C", time: at(10))])
    let foreign = ReportEvidence(siteID: "other", kind: .traffic, source: h.ip, time: at(10),
                                 readings: [.init("EXCLUDED", value: 99, time: at(10))])
    var p = InspectionProject(siteID: replaySite.id, name: "EXCLUDED", client: "EXCLUDED")
    let device = InspectionDevice(name: h.name!, ip: h.ip, checks: [.label], rule: .init())
    p.devices.append(device)
    try p.record(.init(status: .pass, rule: .init(), note: "EXCLUDED", time: at(15)), for: device.tasks[0].id)
    try p.finalize(at: at(20))
    return ReplayInput(site: replaySite, devices: [SnapshotHost(h)], snapshots: [snap], history: history,
                       evidence: [evidence,foreign], project: p)
}

@Test func replayRoundTripAndMasks() throws {
    let input = try fixture()
    var options = ReplaySelection(input: input, window: span)
    let doc = try ReplayArchive(input: input, selection: options)
    let bytes = try doc.encoded()
    let decoded = try ReplayArchive.decode(bytes)
    #expect(decoded.entries == doc.entries && decoded.addresses.isEmpty)
    let serialized = String(decoding: bytes, as: UTF8.self)
    for secret in ["192.0.2.", "Motor-Secret", "10:11:12:13:14:15", "Private Factory", "EXCLUDED", "en5"] {
        #expect(!serialized.contains(secret))
    }
    #expect(decoded.manifest[.inspection] == 1 && decoded.manifest[.traffic] == nil)
    let track = try #require(decoded.tracks.first { $0.kind == .quality })
    #expect(track.sample(at: at(1))?.value == 0)
    #expect(track.sample(at: at(3))?.value == nil)
    #expect(track.sample(at: at(5))?.band == .timeout)
    let modbus = try #require(decoded.tracks.first { $0.kind == .modbus })
    #expect(modbus.sample(at: at(10))?.unit == "°C")
    #expect(modbus.sample(at: at(10))?.value == 22.5)
    #expect(modbus.sample(at: at(11)) == nil)
    options.masked = false
    let full = try ReplayArchive(input: input, selection: options)
    #expect(full.addresses[1] == "192.0.2.5")
    #expect(!String(decoding: try full.encoded(), as: UTF8.self).contains("EXCLUDED"))
    options.kinds = [.modbus]
    let single = try ReplayArchive.decode(ReplayArchive(input: input, selection: options).encoded())
    #expect(single.entries.count == 1 && single.entries.first?.time == at(10))
    options.targets = []
    #expect(throws: Error.self) { try ReplayArchive(input: input, selection: options) }
}

@Test func replayRejectsCorruptionAndPaths() throws {
    let input = try fixture()
    let doc = try ReplayArchive(input: input, selection: .init(input: input, window: span))
    var bytes = try doc.encoded()
    bytes[bytes.count-1] ^= 0xff
    #expect(throws: Error.self) { try ReplayArchive.decode(bytes) }
    #expect(throws: Error.self) { try ReplayArchive.decode(Data()) }
    #expect(throws: Error.self) { try ReplayArchive.decode(Data(count: ReplayArchive.maxBytes+1)) }
    let magic = Data("NETSCANNER-REPLAY\n".utf8)
    let raw = try JSONEncoder().encode(doc)
    for key in ["version", "path","manifest"] {
        var payload = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        switch key {
        case "version": payload[key] = 999
        case "path": payload[key] = "../../private"
        default: payload[key] = []
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let packet = magic + Data(SHA256.hash(data: data)) + data
        #expect(throws: Error.self) { try ReplayArchive.decode(packet) }
    }
}

@Test func replayCancellationLeavesNoFile() async throws {
    let input = try fixture()
    let doc = try ReplayArchive(input: input, selection: .init(input: input, window: span))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let job = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try doc.write(to: url)
    }
    do { try await job.value; Issue.record("cancelled save") } catch is CancellationError {}
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try doc.write(to: url)
    #expect(try ReplayArchive.load(from: url).entries == doc.entries)
}

@Test func replayNarrowingWindowFindsFirstAndLastSample() throws {
    var history = QualityHistory()
    for n in 0..<10000 {
        history.record(1, sample: PingSample(t: at(n), rtt: Double(n)), state: .ok, interval: 1)
    }
    let input = ReplayInput(site: replaySite, devices: [], snapshots: [], history: history, evidence: [], project: nil)
    var options = ReplaySelection(input: input, window: DateInterval(start: at(0), end: at(10000)))
    options.kinds = [.quality]
    let archive = try ReplayArchive(input: input, selection: options)
    let track = try #require(archive.tracks.first)
    let indices = track.indices(in: DateInterval(start: at(8750), end: at(8760)))
    #expect(indices == 8750..<8761)
    #expect(track.sample(at: at(8750))?.value == 8750)
    #expect(track.indices(in: DateInterval(start: at(99999), end: at(100000))).isEmpty)
}
