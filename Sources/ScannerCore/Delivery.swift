import Foundation

public enum DeliveryAudience: String, CaseIterable, Codable, Sendable {
    case executive, technical
    public var title: String {
        self == .executive ? String(localized:"主管摘要") : String(localized:"技術明細")
    }
}

public enum DeliveryChapter: String, CaseIterable, Codable, Sendable {
    case summary, checks, revisions, photos, rack, incident
    public var title: String {
        switch self {
        case .summary: String(localized:"驗收摘要")
        case .checks: String(localized:"巡檢明細")
        case .revisions: String(localized:"初驗與複驗")
        case .photos: String(localized:"現場照片")
        case .rack: String(localized:"機櫃與配線")
        case .incident: String(localized:"故障回溯")
        }
    }
}

/// Templates deliberately exclude selected projects, photos, acknowledgements and review masks.
public struct DeliveryTemplate: Codable, Sendable, Equatable, Identifiable {
    public private(set) var id = UUID()
    public var name = ""
    public var brand = ""
    public var title = ""
    public var header = ""
    public var footer = ""
    public var logo: Data?
    public var audience = DeliveryAudience.technical
    public var order = DeliveryChapter.allCases
    public var enabled = Set(DeliveryChapter.allCases)

    public init() {}

    public var valid: Bool {
        order.count == DeliveryChapter.allCases.count && Set(order) == Set(DeliveryChapter.allCases)
        && !enabled.isEmpty && name.count <= 80 && brand.count <= 100 && title.count <= 140
        && header.count <= 70 && footer.count <= 90 && (logo?.count ?? 0) <= 5_000_000
    }

    public mutating func preset(_ audience: DeliveryAudience) {
        self.audience = audience
        enabled = audience == .executive ? [.summary,.revisions,.incident] : Set(DeliveryChapter.allCases)
    }

    public mutating func move(_ item: DeliveryChapter, by delta: Int) {
        guard let position = order.firstIndex(of:item), delta == 1 || delta == -1,
              order.indices.contains(position + delta) else { return }
        order.swapAt(position,position+delta)
    }

    public func copy() -> Self {
        var next = self
        next.id = UUID()
        return next
    }
}

public struct DeliveryPhoto: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let sourceID: UUID
    public let role: PhotoRole
    public let caption: String
    public let bytes: Data
    public let revisions: [Int]

    public static func collect(project: InspectionProject?, ledger: RackLedger, cabinet: UUID?) -> [Self] {
        var items: [Self] = []
        if let project {
            for (i,device) in project.devices.enumerated() {
                for photo in project.photos where photo.deviceID == device.id {
                    let versions = project.revisions.filter { $0.photoIDs.contains(photo.id) }.map(\.id)
                    items.append(Self(id:photo.id,sourceID:device.id,role:photo.role,caption:"#\(i+1)",bytes:photo.jpeg,revisions:versions))
                }
            }
        }
        if let cabinet {
            let mounted = Set(ledger.mounts.filter { $0.cabinet == cabinet }.map(\.id))
            for (i,cable) in ledger.cables.enumerated() where cable.ends.contains(where:{ mounted.contains($0.mount) }) {
                for proof in ledger.proofs where proof.cable == cable.id && proof.kind == .photo {
                    items.append(Self(id:proof.id,sourceID:cable.id,role:.cabinet,caption:"C\(i+1)",bytes:proof.bytes,revisions:[]))
                }
            }
        }
        return items
    }

    public var label: String {
        ([caption,role.title] + revisions.map { "R\($0)" }).joined(separator:" · ")
    }

    /// Pair only the same device's before/after photos. Never borrow a picture from another unit.
    public static func pairs(_ photos: [Self]) -> [[Self]] {
        var rows: [[Self]] = []
        var used = Set<UUID>()
        for image in photos where used.insert(image.id).inserted {
            guard image.role == .before || image.role == .after else { rows.append([image]); continue }
            let role: PhotoRole = image.role == .before ? .after : .before
            if let mate = photos.first(where:{ $0.sourceID == image.sourceID && $0.role == role && !used.contains($0.id) }) {
                used.insert(mate.id)
                rows.append(image.role == .before ? [image,mate] : [mate,image])
            } else { rows.append([image]) }
        }
        return rows
    }
}

public struct ReviewedPhoto: Sendable, Equatable {
    public let id: UUID
    public let masks: [PhotoMask]
    public let pixels: Data

    public init(_ image: DeliveryPhoto, masks: [PhotoMask]) throws {
        id = image.id
        self.masks = masks
        pixels = try PhotoRedaction.burn(masks,into:image.bytes)
    }
}

public struct DeliveryPlan: Sendable, Equatable {
    public var layout = DeliveryTemplate()
    public var projectID: UUID?
    public var cabinetID: UUID?
    public var incidentID: UUID?
    public var photos = Set<UUID>()
    public var reviews: [UUID:ReviewedPhoto] = [:]
    public var date = Date()
    public init() {}

    public func chapters(hasRevisions: Bool) -> [DeliveryChapter] {
        layout.order.filter { chapter in
            guard layout.enabled.contains(chapter) else { return false }
            switch chapter {
            case .checks,.summary: return projectID != nil
            case .revisions: return hasRevisions && projectID != nil
            case .incident: return incidentID != nil
            case .rack: return cabinetID != nil
            case .photos: return !photos.isEmpty
            }
        }
    }

    public func ready(_ available: [DeliveryPhoto], hasRevisions: Bool) -> Bool {
        let pages = chapters(hasRevisions:hasRevisions)
        guard !pages.isEmpty, layout.valid else { return false }
        if pages.contains(.photos) {
            guard photos.isSubset(of:Set(available.map(\.id))),
                  photos.allSatisfy({ reviews[$0]?.id == $0 }) else { return false }
        }
        return true
    }
}
