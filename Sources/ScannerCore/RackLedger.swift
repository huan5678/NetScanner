import Foundation

public enum RackError: LocalizedError {
    case invalid, overlap, occupied, loop, inUse, duplicate
    public var errorDescription: String? {
        switch self {
        case .invalid: String(localized:"請核對名稱、U 位範圍、埠號及線材規格。")
        case .overlap: String(localized:"此 U 位已被占用。")
        case .occupied: String(localized:"同一端點不能接兩條線。")
        case .loop: String(localized:"路徑形成循環，請核對配線架。")
        case .inUse: String(localized:"請先移除或改接相關線材。")
        case .duplicate: String(localized:"識別碼重複或設備已上架。")
        }
    }
}

public struct Cabinet: Identifiable, Equatable, Codable, Sendable {
    public private(set) var id = UUID()
    public var name = ""
    public var units = 42
    public init() {}
}

public struct RackMount: Identifiable, Equatable, Codable, Sendable {
    public private(set) var id = UUID()
    public var cabinet: UUID
    public var asset: UUID?
    public var name = ""
    public var start = 1
    public var height = 1
    public var ports = 24
    public var panel = false
    public var rear = false
    public var reversed = false
    public init(cabinet: UUID) { self.cabinet = cabinet }
    public var highest: Int { start + height - 1 }

    public func opposite(_ jack: RackJack) -> RackJack? {
        guard panel, jack.mount == id, jack.port > 0, jack.port <= ports else { return nil }
        return RackJack(id,port:reversed ? ports+1-jack.port : jack.port,rear:!jack.rear)
    }
}

public struct RackJack: Hashable, Codable, Sendable {
    public var mount: UUID
    public var port: Int
    public var rear: Bool
    public init(_ mount: UUID, port: Int = 1, rear: Bool = false) {
        self.mount = mount
        self.port = port
        self.rear = rear
    }
    public var label: String { (rear ? "R" : "F") + String(port) }
}

public struct RackCable: Identifiable, Equatable, Codable, Sendable {
    public private(set) var id = UUID()
    public var number = ""
    public var first: RackJack
    public var second: RackJack
    public var fiber = false
    public var specification = "Cat 6A"
    public var length = 1.0
    public var color = ""
    public var purpose = ""
    public var cores = 8
    public init(_ first: RackJack, _ second: RackJack) { self.first = first; self.second = second }
    public var ends: [RackJack] { [first,second] }
    public var summary: String {
        [number,specification,length.formatted()+" m",color,purpose,String(cores)].filter { !$0.isEmpty }.joined(separator:" · ")
    }
}

public struct CableProof: Identifiable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case photo, pdf, csv }
    public private(set) var id = UUID()
    public let cable: UUID
    public let time: Date
    public let source: String
    public let kind: Kind
    public let bytes: Data
    public fileprivate(set) var recordedPath: String?

    public init(cable: UUID, source: String, kind: Kind, bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= 16_000_000, (1...200).contains(source.count) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.cable = cable
        self.time = Date()
        self.kind = kind
        self.source = source
        switch kind {
        case .photo: self.bytes = try InspectionPhoto.sanitize(bytes)
        case .pdf:
            guard bytes.starts(with:Data("%PDF-".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
            self.bytes = bytes
        case .csv:
            guard bytes.count <= 2_000_000, let text = String(data:bytes,encoding:.utf8), text.contains(","),
                  text.contains(where:\.isNewline), !text.contains("\0") else { throw CocoaError(.fileReadCorruptFile) }
            self.bytes = bytes
        }
    }
}

public struct CableRoute: Sendable {
    public struct Hop: Sendable {
        public let jack: RackJack
        public let via: UUID?
    }
    public let hops: [Hop]
    public let openEnds: Set<RackJack>
    public let loop: Bool
}

public struct RackLedger: Codable, Sendable {
    public struct Change: Identifiable, Codable, Sendable {
        public let id: UUID
        public let time: Date
        public let subject: UUID
        public let before: String
        public let after: String
    }
    public private(set) var cabinets: [Cabinet] = []
    public private(set) var mounts: [RackMount] = []
    public private(set) var cables: [RackCable] = []
    public private(set) var proofs: [CableProof] = []
    public private(set) var changes: [Change] = []
    public init() {}

    private static func normalized(_ text: String) -> String { text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
    private mutating func log(_ id: UUID, _ before: String?, _ after: String?) {
        changes.append(Change(id:UUID(),time:Date(),subject:id,before:before ?? "—",after:after ?? "—"))
    }

    public mutating func put(_ cabinet: Cabinet) throws {
        guard !Self.normalized(cabinet.name).isEmpty, cabinet.name.count <= 80, (1...60).contains(cabinet.units),
              !mounts.contains(where: { $0.cabinet == cabinet.id && $0.highest > cabinet.units }) else { throw RackError.invalid }
        guard !cabinets.contains(where:{ $0.id != cabinet.id && Self.normalized($0.name) == Self.normalized(cabinet.name) })
            else { throw RackError.duplicate }
        let old = cabinets.first { $0.id == cabinet.id }
        guard old != cabinet else { return }
        cabinets.removeAll { $0.id == cabinet.id }
        cabinets.append(cabinet)
        log(cabinet.id,old.map { $0.name + " · \($0.units)U" },cabinet.name + " · \(cabinet.units)U")
    }

    public mutating func put(_ mount: RackMount) throws {
        guard let rack = cabinets.first(where:{ $0.id == mount.cabinet }),
              !Self.normalized(mount.name).isEmpty, mount.name.count <= 100, (1...rack.units).contains(mount.start),
              (1...rack.units).contains(mount.height), mount.highest <= rack.units, (1...192).contains(mount.ports),
              !(mount.panel && mount.asset != nil) else { throw RackError.invalid }
        for other in mounts where other.id != mount.id {
            if mount.asset != nil && mount.asset == other.asset { throw RackError.duplicate }
            guard other.cabinet == rack.id else { continue }
            if Self.normalized(other.name) == Self.normalized(mount.name) { throw RackError.duplicate }
            if mount.start <= other.highest && other.start <= mount.highest { throw RackError.overlap }
        }
        if let old = mounts.first(where:{ $0.id == mount.id }),
           cables.contains(where:{ $0.ends.contains { $0.mount == mount.id } }),
           old.panel != mount.panel || old.rear != mount.rear || old.reversed != mount.reversed ||
             old.ports != mount.ports || old.asset != mount.asset { throw RackError.inUse }
        let old = mounts.first { $0.id == mount.id }
        guard old != mount else { return }
        let before = old.map { self.summary($0) }
        mounts.removeAll { $0.id == mount.id }
        mounts.append(mount)
        log(mount.id,before,summary(mount))
    }

    public func summary(_ mount: RackMount) -> String {
        let name = cabinets.first { $0.id == mount.cabinet }?.name ?? "—"
        let side = mount.panel ? (mount.reversed ? "F1 ↔ R\(mount.ports)" : "F1 ↔ R1") : (mount.rear ? "R" : "F")
        return "\(name) · U\(mount.start)–\(mount.highest) · \(mount.name) · \(mount.ports) · \(side)"
    }

    public func describe(_ jack: RackJack) -> String {
        guard let m = mounts.first(where:{ $0.id == jack.mount }) else { return "—" }
        let rack = cabinets.first { $0.id == m.cabinet }?.name ?? "—"
        return "\(rack) · U\(m.start) · \(m.name) · \(jack.label)"
    }

    public mutating func put(_ cable: RackCable) throws {
        guard !Self.normalized(cable.number).isEmpty, cable.number.count <= 80, !Self.normalized(cable.specification).isEmpty,
              cable.specification.count <= 80, cable.purpose.count <= 200, cable.color.count <= 60,
              cable.length.isFinite, cable.length > 0, cable.length <= 1_000_000,
              (1...3456).contains(cable.cores), cable.first != cable.second else { throw RackError.invalid }
        for end in cable.ends {
            guard let m = mounts.first(where:{ $0.id == end.mount }), end.port > 0, end.port <= m.ports,
                  m.panel || end.rear == m.rear else { throw RackError.invalid }
        }
        for other in cables where other.id != cable.id {
            if Self.normalized(other.number) == Self.normalized(cable.number) { throw RackError.duplicate }
            if other.ends.contains(where:cable.ends.contains) { throw RackError.occupied }
        }
        let old = cables.first { $0.id == cable.id }
        guard old != cable else { return }
        var trial = self
        trial.cables.removeAll { $0.id == cable.id }
        trial.cables.append(cable)
        let route = trial.trace(from:cable.first)
        guard !route.loop, !route.openEnds.isEmpty ||
              route.hops.first?.jack.mount != route.hops.last?.jack.mount else { throw RackError.loop }
        cables = trial.cables
        log(cable.id,old.map(description),description(cable))
    }

    private func description(_ item: RackCable) -> String {
        item.summary + " · " + describe(item.first) + " ↔ " + describe(item.second)
    }

    public mutating func disconnect(_ id: UUID) {
        guard let cable = cables.first(where:{ $0.id == id }) else { return }
        log(id,description(cable),nil)
        cables.removeAll { $0.id == id }
    }

    public mutating func removeMount(_ id: UUID) throws {
        guard !cables.contains(where:{ $0.ends.contains { $0.mount == id } }) else { throw RackError.inUse }
        guard let mount = mounts.first(where:{ $0.id == id }) else { return }
        log(id,summary(mount),nil)
        mounts.removeAll { $0.id == id }
    }

    public mutating func attach(_ proof: CableProof) throws {
        guard cables.contains(where:{ $0.id == proof.cable }) else { throw RackError.invalid }
        guard proofs.reduce(proof.bytes.count,{ $0+$1.bytes.count }) <= 64_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        var saved = proof
        saved.recordedPath = cables.first { $0.id == proof.cable }.map(description)
        proofs.append(saved)
    }

    public func trace(from start: RackJack) -> CableRoute {
        var links: [RackJack:(RackJack,UUID)] = [:]
        for c in cables {
            links[c.first] = (c.second,c.id)
            links[c.second] = (c.first,c.id)
        }
        let dictionary = Dictionary(mounts.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        var seen: Set<RackJack> = [start]
        var open = Set<RackJack>()
        var touched = false
        func walk(internalFirst: Bool) -> [CableRoute.Hop] {
            var current = start, inside = internalFirst
            var hops = [CableRoute.Hop]()
            while true {
                let next: RackJack
                let via: UUID?
                if inside {
                    guard let paired = dictionary[current.mount]?.opposite(current) else { break }
                    next = paired
                    via = nil
                } else {
                    guard let external = links[current] else { open.insert(current); break }
                    next = external.0
                    via = external.1
                }
                guard seen.insert(next).inserted else { touched = true; break }
                hops.append(.init(jack:next,via:via))
                current = next
                inside.toggle()
            }
            return hops
        }
        let right = walk(internalFirst:false)
        let left = walk(internalFirst:true)
        let sequence = left.reversed().map(\.jack) + [start] + right.map(\.jack)
        let hops = sequence.enumerated().map { i,jack in
            let previous = i > 0 ? links[sequence[i-1]] : nil
            return CableRoute.Hop(jack:jack,via:previous?.0 == jack ? previous?.1 : nil)
        }
        return CableRoute(hops:hops,openEnds:open,loop:touched)
    }
}
