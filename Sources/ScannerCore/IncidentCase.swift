import Foundation

public enum IncidentLane: String, CaseIterable, Codable, Sendable {
    case ping = "Ping", routes = "Route", snmp = "SNMP", modbus = "Modbus", ntp = "NTP",
         tls = "TLS", http = "HTTP", dns = "DNS", wifi = "Wi-Fi", topology = "Link"
    public var title: String {
        switch self {
        case .routes: String(localized:"本機路由")
        case .topology: String(localized:"上游連接")
        default: rawValue
        }
    }
}

public enum IncidentFinding: String, Codable, CaseIterable, Sendable {
    case observed, related, suspected, confirmed, insufficient
    public var title: String {
        switch self {
        case .observed: String(localized:"觀測事實")
        case .related: String(localized:"時間相關")
        case .suspected: String(localized:"疑似原因")
        case .confirmed: String(localized:"人工確認")
        case .insufficient: String(localized:"證據不足")
        }
    }
}

public enum IncidentMark: String, Codable, Sendable {
    case observed, fault, cleared, change, gap, clockUncertain, upstream, inferred
    public var title: String {
        switch self {
        case .observed: String(localized:"觀測事實")
        case .fault: String(localized:"異常")
        case .cleared: String(localized:"已恢復")
        case .change: String(localized:"變更")
        case .gap: String(localized:"取樣缺口")
        case .clockUncertain: String(localized:"時間可信度不足")
        case .upstream: String(localized:"已確認上游")
        case .inferred: String(localized:"關聯待確認")
        }
    }
}

public struct IncidentPoint: Codable, Sendable, Identifiable, Equatable {
    public private(set) var id = UUID()
    public let lane: IncidentLane
    public let mark: IncidentMark
    public var subject: String
    public var parent: String?
    public let time: Date
    public let end: Date?
    public let value: Double?
    public let errorMS: Double?
    public let unit: String
    public init(_ lane: IncidentLane, _ mark: IncidentMark, _ subject: String, at time: Date, end: Date? = nil,
                parent: String? = nil, value: Double? = nil, unit: String = "", errorMS: Double? = nil) {
        self.lane = lane
        self.mark = mark
        self.subject = subject
        self.parent = parent
        self.time = time
        self.end = end
        self.value = value?.isFinite == true ? value : nil
        self.unit = unit
        self.errorMS = errorMS
    }

    public var detail: String {
        var parts = [mark.title]
        if let value { parts.append(value.formatted(.number.precision(.fractionLength(0...3))) + " " + unit) }
        if let errorMS { parts.append("± " + errorMS.formatted(.number.precision(.fractionLength(0...3))) + " ms") }
        if let parent { parts.append("↑ " + parent) }
        return parts.joined(separator:" · ")
    }
}

public struct IncidentCase: Codable, Identifiable, Sendable {
    public private(set) var id = UUID()
    public let anchor: Date
    public let minutes: Int
    public let points: [IncidentPoint]
    public var title = ""
    public var note = ""
    public var finding = IncidentFinding.observed
    public var cursor: Date
    public static let spans = [1,5,15,60]
    public var window: DateInterval {
        let seconds = Double(minutes)*60
        return DateInterval(start:anchor.addingTimeInterval(-seconds),duration:seconds*2)
    }

    public init(anchor: Date,minutes: Int,points: [IncidentPoint]) {
        self.anchor = anchor
        let width = Self.spans.contains(minutes) ? minutes : 5
        self.minutes = width
        cursor = anchor
        self.points = points.filter { abs($0.time.timeIntervalSince(anchor)) <= Double(width*60) }
            .sorted { $0.time < $1.time }
    }

    public var affected: Set<String> { Set(points.filter { $0.mark == .fault }.map(\.subject)) }
    public var missing: [IncidentLane] {
        let present = Set(points.map(\.lane))
        return IncidentLane.allCases.filter { !present.contains($0) }
    }
    public var canSave: Bool {
        !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        title.count <= 120 && note.count <= 2000 && !points.isEmpty && points.count <= 5000 &&
        (finding != .confirmed || !note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
    }
    public func snapshot() -> Self {
        var copy = self
        copy.id = UUID()
        return copy
    }

    /// No interpolation over missing evidence. Only a nearby or explicitly spanning observation counts.
    public func atCursor(_ lane: IncidentLane) -> IncidentPoint? {
        points.filter { $0.lane == lane && ($0.time <= cursor && cursor <= ($0.end ?? $0.time)
            || abs($0.time.timeIntervalSince(cursor)) <= 1) }.min {
                abs($0.time.timeIntervalSince(cursor)) < abs($1.time.timeIntervalSince(cursor))
            }
    }
    public var clock: IncidentPoint? {
        guard let p = points.last(where: { $0.lane == .ntp && $0.time <= cursor }),
              cursor.timeIntervalSince(p.time) <= 192 else { return nil }
        return p
    }

    /// Both export formats share the same pseudonyms. Never copy site names, addresses,
    /// free-form notes, raw event descriptions or network identifiers into the replay.
    public var masked: Self {
        var ids = [String:Int]()
        func token(_ name: String) -> String {
            if ids[name] == nil { ids[name] = ids.count+1 }
            return "#\(ids[name]!)"
        }
        let anonymous = points.map { item -> IncidentPoint in
            var result = item
            result.subject = token(item.subject)
            result.parent = item.parent.map(token)
            return result
        }
        var copy = Self(anchor:anchor,minutes:minutes,points:anonymous)
        copy.cursor = cursor
        copy.finding = finding
        return copy
    }
}

extension ReplayArchive {
    public init(incident: IncidentCase) throws {
        let file = incident.masked
        guard !file.points.isEmpty else { throw Problem.empty }
        guard file.points.count <= 5000, file.window.contains(file.cursor) else { throw Problem.tooLarge }
        version = 3
        created = Date()
        window = file.window
        masked = true
        addresses = [:]
        finding = file.finding
        caseCursor = file.cursor
        manifest = [.incident:file.points.count]
        entries = file.points.map { item in
            ReplayEntry(kind:.incident,device:Int(item.subject.dropFirst()) ?? 0,field:item.lane.rawValue,
                        time:item.time,end:item.end,value:item.value,unit:item.unit,mark:item.mark,
                        parent:item.parent.flatMap { Int($0.dropFirst()) },errorMS:item.errorMS)
        }
        guard self.incident != nil else { throw Problem.invalid }
    }

    public var incident: IncidentCase? {
        guard version == 3, masked, let finding, let caseCursor, window.contains(caseCursor),
              let minutes = IncidentCase.spans.first(where:{ Double($0*120) == window.duration }),
              entries.count <= 5000, addresses.isEmpty else { return nil }
        var points: [IncidentPoint] = []
        for entry in entries {
            guard entry.kind == .incident, let lane = IncidentLane(rawValue:entry.field), let mark = entry.mark,
                  window.contains(entry.time), (1...10000).contains(entry.device),
                  entry.parent.map({ (1...10000).contains($0) }) ?? true,
                  entry.end.map({ $0 >= entry.time && window.contains($0) }) ?? true,
                  entry.errorMS.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  let unit = entry.unit, ["","ms","dBm","s","d","%"].contains(unit) else { return nil }
            points.append(IncidentPoint(lane,mark,"#\(entry.device)",at:entry.time,end:entry.end,
                            parent:entry.parent.map { "#\($0)" },value:entry.value,unit:unit,errorMS:entry.errorMS))
        }
        var file = IncidentCase(anchor:window.start.addingTimeInterval(window.duration/2),minutes:minutes,points:points)
        file.finding = finding
        file.cursor = caseCursor
        return file
    }
}
