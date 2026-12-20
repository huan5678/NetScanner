import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import ScannerCore

private func measuredProject() throws -> InspectionProject {
    var project = InspectionProject(siteID: "A", name: "Unit", client: "Example")
    for (i, value) in [37,46,33].enumerated() {
        let device = InspectionDevice(name: "Motor \(i)", ip: "192.0.2.\(i+1)", checks: [.latency], rule: .init())
        project.devices.append(device)
        try project.record(.init(status: .fail, rule: .init(), value: Double(value)), for: device.tasks[0].id)
    }
    return project
}

@Test func revisionFreezesAndRequiresFreshEvidence() throws {
    var p = try measuredProject()
    let before = p.tasks.flatMap(\.samples)
    let all = Set(p.tasks.map(\.id))
    try p.finalize()
    #expect(p.locked && p.pending.isEmpty)
    #expect(throws: Error.self) { try p.record(before[0], for: p.tasks[0].id) }
    var revised = InspectionRule()
    revised.limit = 40
    try p.reassess(rule: revised, selected: all, reason: "v2")
    #expect(p.tasks.flatMap(\.samples) == before)
    #expect(p.revisions[1].measured.isEmpty)
    let id = p.tasks[1].id
    try p.beginRetest([id], reason: "Replace cable")
    #expect(!p.canFreeze && p.pending.count == 1)
    #expect(throws: Error.self) { try p.finalize() }
    #expect(throws: Error.self) { try p.record(.init(status: .pass, rule: revised, value: 2, time: .distantPast), for: id) }
    try p.record(.init(status: .missing, rule: revised), for: id)
    #expect(!p.canFreeze)
    try p.record(.init(status: .pass, rule: revised, value: 17), for: id)
    try p.finalize()
    let loaded = try JSONDecoder().decode(InspectionProject.self, from: JSONEncoder().encode(p))
    #expect(loaded.revisions.map { $0.tasks.filter { $0.status == .fail }.count } == [3,1,0])
    #expect(loaded.revisions[0].tasks.map(\.rule.limit) == [30,30,30])
    #expect(loaded.revisions[2].measured == [id])
    let old = loaded.snapshot(loaded.revisions[0])
    #expect(old.tasks.flatMap(\.samples) == before)
    #expect(loaded.copy(name: "next").revisions.isEmpty)
}

@Test func revisionInsufficientEvidenceAndOldSchema() throws {
    var p = InspectionProject(siteID: "A", name: "Test", client: "Test")
    let d = InspectionDevice(name: "Unit", ip: "192.0.2.1", checks: [.latency,.service], rule: .init())
    p.devices.append(d)
    for item in d.tasks { try p.record(.init(status: .fail, rule: item.rule), for: item.id) }
    let data = try JSONEncoder().encode(p)
    var old = try JSONDecoder().decode(InspectionProject.self, from: data)
    #expect(old.revisions.isEmpty && old.photos.isEmpty)
    try old.finalize()
    var rule = InspectionRule()
    rule.limit = 50
    rule.port = 8443
    try old.reassess(rule: rule, selected: Set(d.tasks.map(\.id)), reason: "new criteria")
    #expect(old.count(.missing) == 2)
    #expect(old.tasks.flatMap(\.samples) == p.tasks.flatMap(\.samples))
}

@Test func revisionPhotoRemovesSourceMetadataAndRequiresInclusion() throws {
    let ctx = try #require(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.setFillColor(gray: 0.6, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
    let input = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(input, UTType.jpeg.identifier as CFString, 1, nil))
    let metadata: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "PRIVATE-IMAGE-NAME.jpg"],
                                     kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 23.123, kCGImagePropertyGPSLatitudeRef: "N"]]
    let image = try #require(ctx.makeImage())
    CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    func properties(_ bytes: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }
    let original = try properties(input as Data)
    #expect(original[kCGImagePropertyGPSDictionary] != nil)
    var p = try measuredProject()
    let photo = try InspectionPhoto(data: input as Data, deviceID: p.devices[0].id, role: .cabinet)
    let clean = try properties(photo.jpeg)
    #expect(clean[kCGImagePropertyGPSDictionary] == nil)
    #expect(!String(describing: clean).contains("PRIVATE-IMAGE-NAME"))
    #expect(photo.jpeg.range(of: Data("PRIVATE-IMAGE-NAME".utf8)) == nil)
    try p.attach(photo)
    func report(_ work: InspectionProject) -> AcceptanceReport {
        AcceptanceReport(.init(site: Site(id: "A",name: "Test"), snapshots: [], evidence: [], history: .init(), inspection: work), work.draft)
    }
    #expect(report(p).attachments.isEmpty)
    p.includePhoto(photo.id,true)
    try p.finalize()
    p.includePhoto(photo.id,false)
    #expect(report(p).attachments.isEmpty)
    #expect(report(p.snapshot(p.revisions[0])).attachments.count == 1)
    #expect(throws: Error.self) { try InspectionPhoto.sanitize(Data("not an image".utf8)) }
}
