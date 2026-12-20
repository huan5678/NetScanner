import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

public struct LabelRegister: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case issue, revoke, printJob, pdf, png
        public var title: String {
            switch self {
            case .issue: String(localized: "發行標籤")
            case .revoke: String(localized: "撤銷標籤")
            case .printJob: String(localized: "送交列印")
            case .pdf: "PDF"
            case .png: "PNG"
            }
        }
    }
    public struct Event: Identifiable, Codable, Sendable {
        public let id: UUID
        public let time: Date
        public let action: Action
        public let devices: [UUID]
    }

    private var active: [UUID:UUID] = [:]
    public private(set) var events: [Event] = []
    public init() {}

    public func code(for id: UUID) -> String? {
        active[id].map { "NS1-" + $0.uuidString }
    }

    public func resolve(_ text: String, in assets: [Asset]) -> UUID? {
        resolve(text,allowed:Set(assets.filter { !$0.candidate }.map(\.id)))
    }

    public func resolve(_ text: String, allowed: Set<UUID>) -> UUID? {
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard token.utf8.count == 40, token.hasPrefix("NS1-"),
              let value = UUID(uuidString:String(token.dropFirst(4))),
              let id = active.first(where: { $0.value == value })?.key,
              code(for:id) == token,
              allowed.contains(id) else { return nil }
        return id
    }

    public mutating func record(_ action: Action, devices: [UUID], at time: Date = Date()) throws {
        guard !devices.isEmpty, Set(devices).count == devices.count else { throw CocoaError(.fileWriteUnknown) }
        switch action {
        case .issue:
            guard devices.allSatisfy({ active[$0] == nil }) else { throw CocoaError(.fileWriteFileExists) }
            for device in devices { active[device] = UUID() }
        case .revoke, .pdf, .png, .printJob:
            guard devices.allSatisfy({ active[$0] != nil }) else { throw CocoaError(.fileNoSuchFile) }
            if action == .revoke { for device in devices { active[device] = nil } }
        }
        events.append(Event(id: UUID(),time: time,action: action,devices: devices))
    }
}

public enum AssetQR {
    public static func image(_ payload: String) throws -> CGImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let raw = filter.outputImage else { throw CocoaError(.fileWriteUnknown) }
        // Keep a four-module white quiet zone. Integer scaling avoids interpolating the modules.
        let bounds = raw.extent.insetBy(dx: -4, dy: -4)
        let tile = raw.composited(over: CIImage(color: .white).cropped(to: bounds))
            .transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let result = CIContext().createCGImage(tile,from: tile.extent) else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    public static func read(_ bytes: Data) throws -> String {
        guard bytes.count <= 32_000_000,
              let src = CGImageSourceCreateWithData(bytes as CFData,nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:3200
              ] as CFDictionary),
              let detector = CIDetector(ofType:CIDetectorTypeQRCode,context:nil,options:[CIDetectorAccuracy:CIDetectorAccuracyHigh])
        else { throw CocoaError(.fileReadCorruptFile) }
        let codes = detector.features(in: CIImage(cgImage: preview)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        guard codes.count == 1, let only = codes.first else { throw CocoaError(.fileReadCorruptFile) }
        return only
    }
}

public struct LabelSheet: Sendable {
    public let paper: CGSize
    public let label: CGSize
    public let columns: Int
    public let capacity: Int
    public let origin: CGPoint

    public init?(widthMM: Int, heightMM: Int, single: Bool) {
        guard (38...100).contains(widthMM), (20...60).contains(heightMM), widthMM >= heightMM + 14 else { return nil }
        let mm: CGFloat = 72 / 25.4
        label = CGSize(width: CGFloat(widthMM)*mm, height: CGFloat(heightMM)*mm)
        paper = single ? label : CGSize(width: 210*mm, height: 297*mm)
        columns = single ? 1 : 194 / widthMM
        let rows = single ? 1 : 281 / heightMM
        capacity = columns * rows
        origin = CGPoint(x:(paper.width-CGFloat(columns)*label.width)/2, y:(paper.height-CGFloat(rows)*label.height)/2)
    }

    public func rect(_ position: Int) -> CGRect {
        CGRect(origin:CGPoint(x:origin.x + CGFloat(position % columns)*label.width,
                              y:origin.y + CGFloat(position % capacity / columns)*label.height),size:label)
    }
}
