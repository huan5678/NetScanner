import Foundation
import Testing
@testable import ScannerCore

private let incidentTime = Date(timeIntervalSince1970:1_777_000_000)
private func incidentFixture(_ minutes: Int) -> IncidentCase {
    var file = IncidentCase(anchor:incidentTime,minutes:minutes,points:[
        IncidentPoint(.ping,.fault,"192.0.2.3",at:incidentTime.addingTimeInterval(-50),end:incidentTime),
        IncidentPoint(.topology,.upstream,"192.0.2.3",at:incidentTime,parent:"private-switch"),
        IncidentPoint(.wifi,.gap,"en0",at:incidentTime.addingTimeInterval(1)),
        IncidentPoint(.ntp,.observed,"clock.example.test",at:incidentTime.addingTimeInterval(-10),value:-1.2,unit:"ms",errorMS:0.4),
        IncidentPoint(.snmp,.fault,"private-switch",at:incidentTime.addingTimeInterval(90)),
        IncidentPoint(.ntp,.clockUncertain,"clock.example.test",at:incidentTime.addingTimeInterval(120))
    ])
    file.title = "private-title"
    file.note = "private-note"
    file.finding = .suspected
    return file
}

@Test func reviewWindowDoesNotExtrapolateOrPromoteCauses() {
    var file = incidentFixture(1)
    #expect(file.points.count == 4)
    #expect(file.atCursor(.ping)?.mark == .fault)
    #expect(file.clock?.errorMS == 0.4)
    #expect(file.affected == ["192.0.2.3"])
    #expect(file.missing.contains(.snmp))
    file.cursor = incidentTime.addingTimeInterval(12)
    #expect(file.atCursor(.ping) == nil && file.atCursor(.wifi) == nil)
    #expect(file.finding == .suspected)
    file.finding = .confirmed
    file.note = " "
    #expect(!file.canSave)
    file.note = "Checked on site"
    #expect(file.canSave)
    #expect(file.snapshot().id != file.id)
}

@Test func incidentReplayKeepsCursorAndMasksLinkedTargets() throws {
    for span in IncidentCase.spans {
        var file = incidentFixture(span)
        file.cursor = incidentTime.addingTimeInterval(11)
        let data = try ReplayArchive(incident:file).encoded()
        let text = String(decoding:data,as:UTF8.self)
        #expect(!text.contains("private-") && !text.contains("example.test") && !text.contains("192.0.2") && !text.contains("en0"))
        let archive = try ReplayArchive.decode(data)
        let restored = try #require(archive.incident)
        #expect(archive.version == 3 && archive.masked)
        #expect(restored.finding == .suspected)
        #expect(restored.note.isEmpty && restored.title.isEmpty)
        #expect(restored.minutes == span && restored.cursor == file.cursor)
        #expect(restored.points.map(\.mark) == file.points.map(\.mark))
        #expect(restored.points.map(\.time) == file.points.map(\.time))
        #expect(restored.clock?.errorMS == 0.4)
        let wire = try #require(restored.points.first { $0.lane == .topology })
        #expect(wire.subject == restored.points.first { $0.lane == .ping }?.subject)
        if span != 1 { #expect(wire.parent == restored.points.first { $0.lane == .snmp }?.subject) }
    }
}

@Test func invalidCaseCannotEnterReplay() throws {
    let point = IncidentPoint(.ntp,.observed,"QA",at:incidentTime,value:4,unit:"unknown")
    let file = IncidentCase(anchor:incidentTime,minutes:1,points:[point])
    #expect(throws:(any Error).self) { try ReplayArchive(incident:file) }
    var out = incidentFixture(5)
    out.cursor = .distantFuture
    #expect(throws:(any Error).self) { try ReplayArchive(incident:out) }
    var shifted = incidentFixture(60)
    shifted.cursor = incidentTime.addingTimeInterval(120)
    #expect(shifted.clock?.mark == .clockUncertain)
    shifted.cursor = incidentTime.addingTimeInterval(400)
    #expect(shifted.clock == nil)
}
