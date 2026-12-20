import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Fractions of the oriented source image, with the origin at its upper-left.
public struct PhotoMask: Codable, Identifiable, Equatable, Sendable {
    public private(set) var id = UUID()
    public let rect: CGRect
    public init?(_ rect: CGRect) {
        guard [rect.origin.x,rect.origin.y,rect.width,rect.height].allSatisfy(\.isFinite) else { return nil }
        let clipped = rect.standardized.intersection(CGRect(x:0,y:0,width:1,height:1))
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        self.rect = clipped
    }
    public init?(vision: CGRect) {
        self.init(CGRect(x:vision.minX,y:1-vision.maxY,width:vision.width,height:vision.height)
            .insetBy(dx:-0.009,dy:-0.012))
    }

    public func pixels(width: Int,height: Int) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x:rect.minX*w,y:(1-rect.maxY)*h,width:rect.width*w,height:rect.height*h)
            .integral.intersection(CGRect(x:0,y:0,width:w,height:h))
    }
}

public enum PhotoRedaction {
    // InspectionPhoto.sanitize has already applied EXIF orientation and bounded the raster.
    private static func image(_ data: Data) throws -> CGImage {
        guard data.count <= 25_000_000, let source = CGImageSourceCreateWithData(data as CFData,nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height),
              let result = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    /// Keep just rectangles. Neither the recognized strings nor a hidden text layer are stored.
    public static func suggestions(_ source: Data) throws -> [PhotoMask] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["en-US","zh-Hant","zh-Hans","ja-JP","ko-KR"].filter(supported.contains)
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage:try image(source),options:[:]).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { PhotoMask(vision:$0.boundingBox) }
    }

    /// Render into a new opaque bitmap. The PDF renderer only receives these bytes.
    public static func burn(_ masks: [PhotoMask], into source: Data) throws -> Data {
        let input = try image(source)
        let w = input.width, h = input.height
        guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let bounds = CGRect(x:0,y:0,width:w,height:h)
        context.setFillColor(gray:1,alpha:1)
        context.fill(bounds)
        context.draw(input,in:bounds)
        context.setShouldAntialias(false)
        context.setFillColor(gray:0,alpha:1)
        for mask in masks {
            let box = mask.pixels(width:w,height:h)
            guard !box.isNull && !box.isEmpty else { throw CocoaError(.fileWriteUnknown) }
            context.fill(box)
        }
        let bytes = NSMutableData()
        guard let result = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination,result,nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }
}
