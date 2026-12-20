import Foundation
import Testing
@testable import ScannerCore

@Test func labelSurvivesIPChangeButNotRevocationOrOtherSites() throws {
    var ledger = AssetLedger(siteID: "site")
    let id = try ledger.addManual(name:"PLC",address: DeviceAddress("192.0.2.1")!)
    var labels = LabelRegister()
    try labels.record(.issue,devices:[id])
    let old = try #require(labels.code(for:id))
    #expect(!old.contains("192.0.2.1"))
    #expect(!old.contains(id.uuidString))
    #expect(!old.contains("PLC"))
    #expect(labels.resolve(old,in:[]) == nil)
    #expect(LabelRegister().resolve(old,in:ledger.assets) == nil)
    try ledger.associate(AssetEvidence(source:.manual,sourceID:"2",address: DeviceAddress("192.0.2.2")!,observed:Date()),with:id)
    #expect(labels.resolve(old.lowercased()+"\r\n",in:ledger.assets) == id)
    #expect(labels.resolve("https://example.invalid/"+old,in:ledger.assets) == nil)
    try labels.record(.printJob,devices:[id])
    try labels.record(.revoke,devices:[id])
    try labels.record(.issue,devices:[id])
    let copy = try JSONDecoder().decode(LabelRegister.self,from:JSONEncoder().encode(labels))
    #expect(copy.code(for:id) != old)
    #expect(copy.resolve(old,in:ledger.assets) == nil)
    #expect(copy.events.map(\.action) == [.issue,.printJob,.revoke,.issue])
}

@Test func labelSheetBoundsAndPaging() throws {
    #expect(LabelSheet(widthMM:40,heightMM:30,single:true) == nil)
    #expect(LabelSheet(widthMM:101,heightMM:20,single:false) == nil)
    for single in [true,false] {
        let sheet = try #require(LabelSheet(widthMM:62,heightMM:30,single:single))
        #expect(sheet.capacity == (single ? 1 : 27))
        #expect(sheet.rect(0) == sheet.rect(sheet.capacity))
        let bounds = CGRect(origin:.zero,size:sheet.paper)
        for i in 0..<sheet.capacity { #expect(bounds.contains(sheet.rect(i))) }
    }
}

@MainActor @Test func labelRegisterPersistenceAndIsolation() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:base) }
    let id = UUID()
    func load(_ site: String) -> SiteRecord<LabelRegister> {
        SiteRecord(base:base,siteID:site,name:"assetLabels",initial:LabelRegister())
    }
    let book = load("A")
    #expect(book.change { try $0.record(.issue,devices:[id]) })
    #expect(!book.change { try $0.record(.issue,devices:[UUID(),id]) })
    #expect(book.value.events.count == 1)
    #expect(load("A").value.code(for:id) == book.value.code(for:id))
    #expect(load("B").value.code(for:id) == nil)
}

@Test func qrRejectsNonImage() {
    #expect(throws: (any Error).self) { try AssetQR.read(Data("invalid".utf8)) }
}
