import Foundation
import Observation

/// Port identities retain the full module path. ifIndex is only used for live panel lookup.
public struct SwitchPort: Hashable, Codable, Sendable {
    public let device: UUID
    public let slot: String
    public init?(device: UUID, slot: String) {
        let canonical = slot.replacingOccurrences(of: #"^([a-zA-Z+]+)/([0-9]+)$"#, with: "$1$2", options: .regularExpression)
        guard let port = PanelPort.parse(canonical, index: 0, mapped: false) else { return nil }
        self.device = device
        self.slot = port.id
    }

    public func panelPort(_ ports: [PanelPort], layout: PortLayout) -> PanelPort? {
        let matches = ports.filter { layout.slot(for: $0.id) == slot }
        return matches.count == 1 ? matches.first : nil
    }
}

public enum WireConfidence: String, Codable, CaseIterable, Sendable {
    case verified, manual, inferred, indirect, shared, conflicting, stale, unknown
    public var title: String {
        switch self {
        case .verified: String(localized: "已確認")
        case .manual: String(localized: "人工關聯")
        case .inferred: String(localized: "推估")
        case .indirect: String(localized: "間接連接")
        case .shared: String(localized: "共用埠")
        case .conflicting: String(localized: "證據衝突")
        case .stale: String(localized: "已過期")
        case .unknown: String(localized: "未知")
        }
    }
    public var pattern: [CGFloat] {
        switch self {
        case .verified: []
        case .manual: [12,4]
        case .inferred: [5,5]
        case .shared, .indirect: [7,3,2,3]
        case .conflicting: [2,2]
        case .stale, .unknown: [1,5]
        }
    }
}

public struct Wire: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let port: SwitchPort
    public let target: UUID
    public let source: String
    public let time: Date
    public let claim: WireConfidence

    public init(port: SwitchPort, target: UUID, source: String, time: Date, claim: WireConfidence) {
        id = UUID()
        self.port = port
        self.target = target
        self.source = source
        self.time = time
        self.claim = claim
    }
    public var valid: Bool {
        port.device != target && !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && source.count <= 180 &&
        [.verified,.manual,.inferred,.indirect].contains(claim)
    }
}

public struct Topology: Codable, Sendable {
    public let siteID: String
    public private(set) var wires: [Wire] = []
    private var undoStack: [[Wire]] = []
    public var canUndo: Bool { !undoStack.isEmpty }
    public init(siteID: String) { self.siteID = siteID }

    public mutating func apply(_ links: [Wire], assets: Set<UUID>, correcting: Bool = false) throws {
        guard !links.isEmpty, links.allSatisfy({ $0.valid && assets.contains($0.port.device) && assets.contains($0.target) }),
              !correcting || links.count == 1 else { throw CocoaError(.fileReadCorruptFile) }
        var next = wires
        if correcting { next.removeAll { $0.target == links[0].target } }
        var known = Set(next.map { Key($0) })
        for wire in links where known.insert(Key(wire)).inserted { next.append(wire) }
        guard next != wires else { return }
        guard next.count <= 10000 else { throw CocoaError(.fileReadTooLarge) }
        undoStack = Array(undoStack.suffix(19)) + [wires]
        wires = next
    }

    private struct Key: Hashable {
        let port: SwitchPort
        let target: UUID
        let source: String
        let time: Date
        let claim: WireConfidence
        init(_ w: Wire) { port = w.port; target = w.target; source = w.source; time = w.time; claim = w.claim }
    }

    public mutating func undo() {
        if let previous = undoStack.popLast() { wires = previous }
    }

    public static let header = ["site","switch","port","device","source","time","kind"]
    public static func parse(_ text: String, site: Site, assets: [Asset]) throws -> [Wire] {
        let numbers = Dictionary(grouping: assets.filter { !$0.number.isEmpty }, by: \.number)
        let ids = Set(assets.map(\.id))
        let formatter = ISO8601DateFormatter()
        func resolve(_ s: String) -> UUID? {
            if let id = UUID(uuidString: s), ids.contains(id) { return id }
            if let records = numbers[s], records.count == 1 { return records[0].id }
            return nil
        }
        return try SiteCSV.read(text, header: header).map { fields in
            guard fields.count == 7, fields[0] == site.id || fields[0] == site.name,
                  let parent = resolve(fields[1]), let target = resolve(fields[3]),
                  let port = SwitchPort(device: parent, slot: fields[2]),
                  let time = formatter.date(from: fields[5]), let kind = WireConfidence(rawValue: fields[6]) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let link = Wire(port: port, target: target, source: fields[4], time: time, claim: kind)
            guard link.valid else { throw CocoaError(.fileReadCorruptFile) }
            return link
        }
    }

    public var export: [[String]] {
        let formatter = ISO8601DateFormatter()
        return [Self.header] + wires.map { w in
            [siteID,w.port.device.uuidString,w.port.slot,w.target.uuidString,w.source,formatter.string(from: w.time),w.claim.rawValue]
        }
    }
}

public struct TopologyGraph: Sendable {
    public let wires: [Wire]
    public let states: [UUID:WireConfidence]
    public let layers: [[UUID]]

    public init(assets: [Asset], wires: [Wire], now: Date) {
        self.wires = wires
        let known = Set(assets.map(\.id))
        let pending = Set(assets.filter(\.candidate).map(\.id))
        let byPort = Dictionary(grouping: wires, by: \.port).mapValues { Set($0.map(\.target)) }
        let upstream = Dictionary(grouping: wires, by: \.target).mapValues { Set($0.map(\.port)) }
        let indirect = Set(wires.filter { $0.claim == .indirect }.map(\.target))
        var children: [UUID:Set<UUID>] = [:]
        var degree: [UUID:Int] = [:]
        for link in wires where known.contains(link.port.device) && known.contains(link.target) {
            if children[link.port.device,default: []].insert(link.target).inserted { degree[link.target,default:0] += 1 }
        }
        let order = Dictionary(uniqueKeysWithValues: assets.enumerated().map { ($1.id, $0) })
        var queue = assets.map(\.id).filter { degree[$0] == nil }
        var visited = Set<UUID>(), levels: [[UUID]] = []
        while !queue.isEmpty {
            levels.append(queue)
            let layer = queue
            queue = []
            for id in layer {
                visited.insert(id)
                for child in (children[id] ?? []).sorted(by: { order[$0,default:0] < order[$1,default:0] }) {
                    degree[child,default:0] -= 1
                    if degree[child] == 0 { queue.append(child) }
                }
            }
        }
        let cyclic = known.subtracting(visited)
        if !cyclic.isEmpty { levels.append(cyclic.sorted { $0.uuidString < $1.uuidString }) }
        layers = levels
        var states: [UUID:WireConfidence] = [:]
        for wire in wires {
            let age = now.timeIntervalSince(wire.time)
            let state: WireConfidence
            if !known.contains(wire.port.device) || !known.contains(wire.target) || age < 0 { state = .unknown }
            else if (upstream[wire.target]?.count ?? 0) > 1 || cyclic.contains(wire.target) { state = .conflicting }
            else if (byPort[wire.port]?.count ?? 0) > 1 { state = .shared }
            else if indirect.contains(wire.target) { state = .indirect }
            else if age > 30*86400 { state = .stale }
            else if wire.claim == .verified && (pending.contains(wire.target) || pending.contains(wire.port.device)) { state = .unknown }
            else { state = wire.claim }
            states[wire.id] = state
        }
        self.states = states
    }

    /// Keep a bounded neighborhood on screen, including upstream context for later pages.
    public func page(_ index: Int, matching: Set<UUID>, focus: UUID?) -> (Set<UUID>,Int) {
        let list = layers.flatMap { $0 }.filter(matching.contains)
        let pageSize = 8
        let count = max(1,(list.count+pageSize-1)/pageSize)
        var visible = Set(list.dropFirst(max(0,min(index,count-1))*pageSize).prefix(pageSize))
        if let focus, matching.contains(focus) { visible.insert(focus) }
        for _ in 0..<3 {
            let parents = wires.filter { visible.contains($0.target) }.map(\.port.device)
            let unique = Set(parents).subtracting(visible)
            if unique.isEmpty { break }
            let extra = unique.sorted { $0.uuidString < $1.uuidString }.prefix(max(0,16-visible.count))
            visible.formUnion(extra)
        }
        return (visible,count)
    }

    public struct Difference: Identifiable, Sendable {
        public let id: UUID
        public let before: [Wire]
        public let after: [Wire]
    }

    public static func compare(_ a: ScanSnapshot, _ b: ScanSnapshot) -> [Difference]? {
        guard a.siteID == b.siteID, a.id != b.id, let left = a.topology, let right = b.topology,
              !a.limited, !b.limited else { return nil }
        let old = Dictionary(grouping: left, by: \.target)
        let new = Dictionary(grouping: right, by: \.target)
        return Set(old.keys).union(new.keys).sorted { $0.uuidString < $1.uuidString }.compactMap { id in
            let before = old[id] ?? [], after = new[id] ?? []
            guard before != after else { return nil }
            return .init(id: id, before: before, after: after)
        }
    }
}

@MainActor @Observable public final class TopologyBook {
    public private(set) var graph: Topology
    private let store: SiteFile<Topology>
    public var error = ""
    private var blocked = false
    public init(site: Site, base: URL) {
        graph = Topology(siteID: site.id)
        store = SiteFile(base: base, siteID: site.id, name: "topology")
        do {
            if let saved = try store.load() {
                guard saved.siteID == site.id else { throw SnapshotError.wrongSite }
                graph = saved
            }
        } catch { self.error = error.localizedDescription; blocked = true }
    }
    public func change(_ action: (inout Topology) throws -> Void) {
        guard !blocked else { return }
        var next = graph
        do {
            try action(&next)
            try store.save(next)
            graph = next
            error = ""
        } catch { self.error = error.localizedDescription }
    }
}
