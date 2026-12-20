import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

public enum RevisionType: String, Codable, Sendable {
    case initial, rejudge, retest
    public var title: String {
        switch self {
        case .initial: String(localized: "初驗")
        case .rejudge: String(localized: "重新判定")
        case .retest: String(localized: "現場複驗")
        }
    }
}

public struct InspectionRevision: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let type: RevisionType
    public let time: Date
    public let reason: String
    public let conditionVersion: Int
    public let devices: [InspectionDevice]
    public let draft: ReportDraft
    public let photoIDs: Set<UUID>
    public let measured: Set<UUID>
    public var tasks: [InspectionTask] { devices.flatMap(\.tasks) }
    public var title: String { "R\(id) · " + type.title }
}

public struct RetestPlan: Codable, Equatable, Sendable {
    public let start: Date
    public let reason: String
    public let tasks: Set<UUID>
}

public enum PhotoRole: String, CaseIterable, Codable, Sendable {
    case device, cabinet, before, after
    public var title: String {
        switch self {
        case .device: String(localized: "設備")
        case .cabinet: String(localized: "機櫃")
        case .before: String(localized: "施工前")
        case .after: String(localized: "完工")
        }
    }
}

public struct InspectionPhoto: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let deviceID: UUID
    public let role: PhotoRole
    public let jpeg: Data
    public var include = false

    public init(data: Data, deviceID: UUID, role: PhotoRole) throws {
        self.id = UUID()
        self.deviceID = deviceID
        self.role = role
        self.jpeg = try Self.sanitize(data)
    }

    /// Decode the oriented image into a new RGB bitmap. Never copy source properties, file names or thumbnails.
    public static func sanitize(_ data: Data) throws -> Data {
        guard data.count <= 25_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let bad = CocoaError(.fileReadCorruptFile)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.heic.identifier].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height else { throw bad }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw bad }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        let out = NSMutableData()
        guard let pixels = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw bad }
        CGImageDestinationAddImage(destination, pixels, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw bad }
        return out as Data
    }
}

extension InspectionProject {
    public var revisions: [InspectionRevision] { frozen ?? [] }
    public var locked: Bool { !revisions.isEmpty && retest == nil }
    public var photos: [InspectionPhoto] { attachments ?? [] }
    public var canFreeze: Bool {
        guard !tasks.isEmpty, !locked else { return false }
        guard let plan = retest, let previous = revisions.last else { return true }
        let prior = Set(previous.tasks.flatMap(\.samples).map(\.id))
        let fresh = Set(tasks.compactMap { item -> UUID? in
            guard let reading = item.samples.last, reading.time >= plan.start,
                  !prior.contains(reading.id), item.status == .pass || item.status == .fail else { return nil }
            return item.id
        })
        return plan.tasks.isSubset(of: fresh)
    }

    public func allows(_ id: UUID) -> Bool { !locked && (retest?.tasks.contains(id) ?? true) }

    public mutating func attach(_ photo: InspectionPhoto) throws {
        guard devices.contains(where: { $0.id == photo.deviceID }),
              !photos.contains(where: { $0.id == photo.id }),
              photos.reduce(photo.jpeg.count, { $0 + $1.jpeg.count }) <= 32_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        attachments = photos + [photo]
    }

    public mutating func includePhoto(_ id: UUID, _ include: Bool) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        attachments?[i].include = include
    }

    private mutating func freeze(_ type: RevisionType, reason: String, measured: Set<UUID>, time: Date) {
        let item = InspectionRevision(id: revisions.count+1, type: type, time: time, reason: reason,
                                      conditionVersion: conditionVersion, devices: devices, draft: draft,
                                      photoIDs: Set(photos.filter(\.include).map(\.id)), measured: measured)
        frozen = revisions + [item]
        retest = nil
    }

    public mutating func finalize(at time: Date = Date()) throws {
        guard canFreeze else { throw CocoaError(.fileWriteUnknown) }
        if let plan = retest {
            freeze(.retest, reason: plan.reason, measured: plan.tasks, time: time)
        } else {
            freeze(.initial, reason: "", measured: Set(tasks.filter { !$0.samples.isEmpty }.map(\.id)), time: time)
        }
    }

    public mutating func reassess(rule: InspectionRule, selected: Set<UUID>, reason: String, at time: Date = Date()) throws {
        let applicable = Set(tasks.filter { $0.kind.automatic }.map(\.id))
        guard locked, rule.valid, !selected.isEmpty, selected.isSubset(of: applicable),
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.fileWriteUnknown) }
        for i in devices.indices {
            for j in devices[i].tasks.indices where selected.contains(devices[i].tasks[j].id) {
                let kind = devices[i].tasks[j].kind
                if kind == .latency { devices[i].tasks[j].rule.limit = rule.limit }
                if kind == .service { devices[i].tasks[j].rule.port = rule.port }
            }
        }
        conditionVersion += 1
        freeze(.rejudge, reason: reason, measured: [], time: time)
    }

    public mutating func beginRetest(_ ids: Set<UUID>, reason: String, at time: Date = Date()) throws {
        guard locked, !ids.isEmpty, ids.isSubset(of: Set(tasks.map(\.id))),
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.fileWriteUnknown) }
        retest = RetestPlan(start: time, reason: reason, tasks: ids)
        for i in devices.indices {
            for j in devices[i].tasks.indices where ids.contains(devices[i].tasks[j].id) {
                devices[i].tasks[j].awaiting = true
            }
        }
    }

    public func snapshot(_ revision: InspectionRevision) -> Self {
        var result = self
        result.devices = revision.devices
        result.draft = revision.draft
        result.conditionVersion = revision.conditionVersion
        result.retest = nil
        result.frozen = revisions.filter { $0.id <= revision.id }
        result.attachments = photos.filter { revision.photoIDs.contains($0.id) }.map { var p = $0; p.include = true; return p }
        return result
    }
}
