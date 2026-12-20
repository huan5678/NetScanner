import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import ScannerCore

private func fixtureImage() throws -> Data {
    let bitmap = try #require(CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:0,
         space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.setFillColor(gray:1,alpha:1)
    bitmap.fill(CGRect(x:0,y:0,width:100,height:100))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
    let properties: [CFString:Any] = [kCGImagePropertyExifDictionary:[kCGImagePropertyExifUserComment:"QA-HIDDEN-METADATA"],
                                    kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:22.34,kCGImagePropertyGPSLatitudeRef:"N"]]
    CGImageDestinationAddImage(destination,try #require(bitmap.makeImage()),properties as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

@Test func redactionBoundsMatchVisionAndManualSelection() throws {
    let manual = try #require(PhotoMask(CGRect(x:0.6,y:0.4,width:-0.4,height:-0.3)))
    let vision = try #require(PhotoMask(vision:CGRect(x:0.2,y:0.6,width:0.4,height:0.3)))
    #expect(vision.rect.contains(manual.rect))
    let pixels = manual.pixels(width:100,height:100)
    #expect(pixels.contains(CGPoint(x:30,y:78)))
    #expect(!pixels.contains(CGPoint(x:30,y:22)))
    #expect(PhotoMask(.zero) == nil)
    #expect(PhotoMask(CGRect(x:2,y:2,width:1,height:1)) == nil)
    #expect(PhotoMask(CGRect(x:-1,y:-1,width:2,height:2))?.rect == CGRect(x:0,y:0,width:1,height:1))
}

@Test func redactionRewritesImageWithoutMetadata() throws {
    let original = try fixtureImage()
    let mask = try #require(PhotoMask(CGRect(x:0.1,y:0.1,width:0.6,height:0.3)))
    let cleaned = try PhotoRedaction.burn([mask],into:original)
    #expect(!cleaned.contains(original))
    let source = try #require(CGImageSourceCreateWithData(cleaned as CFData,nil))
    let info = try #require(CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any])
    #expect(info[kCGImagePropertyGPSDictionary] == nil)
    // ImageIO derives dimensions when reading a fresh raster, even without source EXIF.
    let exif = info[kCGImagePropertyExifDictionary] as? [CFString:Any] ?? [:]
    let allowed: Set<CFString> = [kCGImagePropertyExifPixelXDimension,kCGImagePropertyExifPixelYDimension]
    #expect(Set(exif.keys).isSubset(of:allowed))
    #expect(exif[kCGImagePropertyExifUserComment] == nil)
    #expect(!String(describing:info).contains("QA-HIDDEN-METADATA"))
    #expect(cleaned.range(of:Data("QA-HIDDEN-METADATA".utf8)) == nil)
    let image = try #require(CGImageSourceCreateImageAtIndex(source,0,nil))
    let bitmap = try #require(CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:400,
         space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.draw(image,in:CGRect(x:0,y:0,width:100,height:100))
    let data = try #require(bitmap.data?.assumingMemoryBound(to:UInt8.self))
    #expect(data[(25*100+30)*4] == 0)
    #expect(data[(75*100+30)*4] > 225)
    #expect(throws:(any Error).self) { try PhotoRedaction.burn([],into:Data()) }
}

@Test func deliveryReviewsAreBoundToOriginalAndCannotBeCopiedWithTemplates() throws {
    let data = try fixtureImage()
    var p = InspectionProject(siteID:"A",name:"Private Project",client:"Private")
    p.devices = [InspectionDevice(name:"QA",ip:"192.0.2.3",checks:[.label],rule:.init()),
                 InspectionDevice(name:"Other",ip:"192.0.2.4",checks:[.label],rule:.init())]
    for (index,role) in [(0,PhotoRole.before),(1,.after),(1,.before)] {
        try p.attach(InspectionPhoto(data:data,deviceID:p.devices[index].id,role:role))
    }
    let photos = DeliveryPhoto.collect(project:p,ledger:RackLedger(),cabinet:nil)
    let groups = DeliveryPhoto.pairs(photos)
    #expect(groups.map(\.count) == [1,2])
    #expect(groups[1].map(\.role) == [.before,.after])
    #expect(groups[1].allSatisfy { $0.sourceID == p.devices[1].id })
    var plan = DeliveryPlan()
    plan.photos = Set(photos.map(\.id))
    plan.projectID = p.id
    #expect(!plan.ready(photos,hasRevisions:false))
    for photo in photos { plan.reviews[photo.id] = try ReviewedPhoto(photo,masks:[]) }
    #expect(plan.ready(photos,hasRevisions:false))
    plan.reviews[photos[0].id] = plan.reviews[photos[1].id]
    #expect(!plan.ready(photos,hasRevisions:false))
    let saved = try JSONEncoder().encode(plan.layout.copy())
    #expect(!String(decoding:saved,as:UTF8.self).contains(p.id.uuidString))
    #expect(plan.layout.copy().id != plan.layout.id)
    #expect(plan.layout == (try JSONDecoder().decode(DeliveryTemplate.self,from:JSONEncoder().encode(plan.layout))))
}

@Test func chaptersExcludeMissingSourcesAndRetainOrder() {
    var draft = DeliveryPlan()
    #expect(draft.chapters(hasRevisions:false).isEmpty)
    draft.projectID = UUID()
    draft.incidentID = UUID()
    draft.layout.move(.checks,by:-1)
    #expect(draft.chapters(hasRevisions:false) == [.checks,.summary,.incident])
    draft.layout.preset(.executive)
    #expect(draft.chapters(hasRevisions:true) == [.summary,.revisions,.incident])
    draft.layout.enabled.remove(.summary)
    #expect(draft.chapters(hasRevisions:true) == [.revisions,.incident])
    draft.layout.order.append(.summary)
    #expect(!draft.layout.valid)
}
