import Foundation

/// 面板識別與 ifIndex 分開，避免設備重啟後將校正套到其他實體埠。
public struct PanelPort: Identifiable, Equatable, Sendable {
    public let index: UInt32
    public let group: String
    public let number: Int
    public let mapped: Bool
    public let optical: Bool
    public var id: String { "\(group)/\(number)" }

    private static let pattern = try! NSRegularExpression(
        pattern: #"^(gigabitethernet|tengigabitethernet|fastethernet|ethernet|gi|te|fa|eth|port|ge|xe|sfp\+?|qsfp\+?)[ -]?((?:[0-9]+/){0,3})([0-9]{1,4})$"#,
        options: .caseInsensitive)

    static func parse(_ name: String, index: UInt32, mapped: Bool) -> PanelPort? {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard let hit = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let type = Range(hit.range(at: 1), in: text),
              let path = Range(hit.range(at: 2), in: text),
              let suffix = Range(hit.range(at: 3), in: text),
              let n = Int(text[suffix]), n > 0 else { return nil }
        let prefix = text[type].lowercased()
        let family = ["gigabitethernet":"gi", "fastethernet":"fa", "tengigabitethernet":"te", "ethernet":"eth"][prefix] ?? prefix
        let module = text[path].split(separator: "/").map(String.init).joined(separator: "/")
        return PanelPort(index: index, group: family.uppercased() + module, number: n,
                         mapped: mapped, optical: family.contains("sfp"))
    }

    // ENTITY-MIB 的預設 logical context，僅接受 port(10) 到 ifIndex 的明確對應。
    static let mapping = OID("1.3.6.1.2.1.47.1.3.2.1.2")!
    static let entityClass = OID("1.3.6.1.2.1.47.1.1.1.1.5")!
    static let entityName = OID("1.3.6.1.2.1.47.1.1.1.1.7")!
    static let ifIndex = OID("1.3.6.1.2.1.2.2.1.1")!
    static let connector = OID("1.3.6.1.2.1.31.1.1.1.17")!
    static let ifType = OID("1.3.6.1.2.1.2.2.1.3")!

    public static func resolve(_ interfaces: [NetInterface], metadata: [SNMPVarBind] = []) -> [PanelPort] {
        let values = Dictionary(metadata.map { ($0.oid, $0.value) }, uniquingKeysWith: { _, b in b })
        var physical: [UInt32: [String]] = [:]
        for entry in metadata where mapping.isPrefix(of: entry.oid) {
            let suffix = entry.oid.parts.dropFirst(mapping.parts.count)
            guard suffix.count == 2, suffix.last == 0, let entity = suffix.first,
                  values[entityClass.appending(entity)] == .integer(10),
                  case .oid(let pointer) = entry.value, let index = pointer.parts.last,
                  pointer == ifIndex.appending(index),
                  case .octets(let name) = values[entityName.appending(entity)] else { continue }
            physical[index, default: []].append(String(decoding: name, as: UTF8.self))
        }
        let candidates = interfaces.compactMap { item -> PanelPort? in
            let index = item.index
            if case .integer(let type) = values[ifType.appending(index)], ![6, 62, 69, 117].contains(type) { return nil }
            if values[connector.appending(index)] == .integer(2) { return nil }
            if let names = physical[index] {
                guard names.count == 1 else { return nil }
                if let mapped = parse(names[0], index: index, mapped: true) { return mapped }
            }
            return parse(item.name, index: index, mapped: false)
        }
        let keys = Dictionary(grouping: candidates, by: \.id)
        let indexes = Dictionary(grouping: candidates, by: \.index)
        return candidates.filter { keys[$0.id]?.count == 1 && indexes[$0.index]?.count == 1 }.sorted {
            $0.group == $1.group ? $0.number < $1.number : $0.group.localizedStandardCompare($1.group) == .orderedAscending
        }
    }

    public static func load(_ client: SNMPClient, interfaces: [NetInterface]) throws -> [PanelPort] {
        var metadata: [SNMPVarBind] = []
        for column in [ifType, connector, mapping, entityClass, entityName] {
            try Task.checkCancellation()
            if column == entityClass || column == entityName {
                guard metadata.contains(where: { mapping.isPrefix(of: $0.oid) }) else { break }
            }
            var rows: [SNMPVarBind] = []
            do {
                try client.walk(column, limit: 8000) { rows.append($0); return !Task.isCancelled }
                metadata += rows
            } catch SNMPError.timeout { break }
            catch { continue }
        }
        return resolve(interfaces, metadata: metadata)
    }
}

public struct PortLayout: Codable, Equatable, Sendable {
    public var doubleRow: Bool
    public var across = false
    public var columns: Int
    public var separateOptical = true
    public var swaps: [String: String] = [:]

    public init(count: Int) {
        doubleRow = count > 8
        columns = count <= 8 ? 8 : 12
    }

    public func slot(for id: String) -> String {
        swaps.first(where: { $0.value == id })?.key ?? id
    }

    public mutating func exchange(_ a: String, _ b: String) {
        let x = swaps[a] ?? a, y = swaps[b] ?? b
        swaps[a] = y
        swaps[b] = x
    }

    public func applies(to ports: [PanelPort]) -> Bool {
        Set(swaps.keys) == Set(swaps.values) && Set(swaps.keys).isSubset(of: ports.map(\.id))
    }

    /// 保留位置鍵，交換的是位置上的介面。缺埠時不套用不完整的排列。
    public func banks(_ ports: [PanelPort]) -> [[PanelPort]] {
        let lookup = Dictionary(ports.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let valid = applies(to: ports)
        let groups = Dictionary(grouping: ports) { separateOptical ? $0.group : "" }
        let cols = min(48, max(1, columns))
        var result: [[PanelPort]] = []
        for key in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let list = groups[key] ?? []
            let paired = doubleRow && !(separateOptical && list.first?.optical == true && list.count <= cols)
            let size = paired ? cols * 2 : cols
            for start in stride(from: 0, to: list.count, by: size) {
                let block = Array(list[start..<min(start + size, list.count)])
                let width = paired ? (block.count + 1) / 2 : block.count
                for row in 0..<(paired ? 2 : 1) {
                    let line = (0..<width).compactMap { col -> PanelPort? in
                        let i = paired && !across ? 2 * col + row : row * width + col
                        guard i < block.count else { return nil }
                        let slot = block[i]
                        if valid, let replacement = swaps[slot.id] { return lookup[replacement] }
                        return slot
                    }
                    if !line.isEmpty { result.append(line) }
                }
            }
        }
        return result
    }

    private static func key(_ device: String) -> String { "traffic.layout." + device }
    public static func load(device: String, defaults: UserDefaults = .standard) -> PortLayout? {
        guard let data = defaults.data(forKey: key(device)) else { return nil }
        return try? JSONDecoder().decode(PortLayout.self, from: data)
    }

    public static func save(_ layout: PortLayout?, device: String, defaults: UserDefaults = .standard) {
        if let layout { defaults.set(try? JSONEncoder().encode(layout), forKey: key(device)) }
        else { defaults.removeObject(forKey: key(device)) }
    }
}
