import Foundation

/// 只延伸相鄰取樣之間的時間。暫停、休眠、離開案場或重啟後從新區段開始。
public struct QualityHistory: Codable, Sendable {
    public enum State: String, Codable, Sendable { case ok, warn, down }

    public struct Span: Codable, Sendable {
        public let start: Date
        public var end: Date
        public let state: State
        public var count: Int
        public var replies: Int
        public var sum: Double
        var precise: Bool?
        public var average: Double? { replies > 0 ? sum / Double(replies) : nil }
        public func duration(in range: DateInterval) -> Double {
            max(0, min(end, range.end).timeIntervalSince(max(start, range.start)))
        }
    }

    public struct Change: Codable, Identifiable, Sendable {
        public let id: UUID
        public let time: Date
        public let text: String
        public let ip: UInt32?
        public let gap: QualityBand?
    }

    public struct Outage: Identifiable, Sendable {
        public let ip: UInt32
        public let start: Date
        public let end: Date
        public let recovered: Bool
        public var id: String { "\(ip)-\(start.timeIntervalSince1970)" }
    }

    public struct Group: Identifiable, Sendable {
        public let id: Date
        public var members: [Outage]
    }

    public private(set) var spans: [UInt32: [Span]] = [:]
    public private(set) var routes: [Change] = []
    public private(set) var notes: [Change] = []
    public private(set) var breaks: [Change] = []
    private var continuing: Set<UInt32> = []
    var blocks: [UInt32: [SampleBlock]]?
    private enum CodingKeys: CodingKey { case spans, routes, notes, breaks, blocks }

    public init() {}

    public mutating func interrupt(_ reason: String, at time: Date, ip: UInt32? = nil, gap: QualityBand = .unsampled) {
        if let ip { continuing.remove(ip) } else { continuing.removeAll() }
        breaks.append(Change(id: UUID(), time: time, text: reason, ip: ip, gap: gap))
    }

    public mutating func route(_ value: String, at time: Date) {
        guard routes.last?.text != value else { return }
        routes.append(Change(id: UUID(), time: time, text: value, ip: nil, gap: nil))
    }

    public mutating func note(_ text: String, at time: Date, ip: UInt32?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        notes.append(Change(id: UUID(), time: time, text: value, ip: ip, gap: nil))
    }

    /// 回傳本次是否剛進入失聯狀態。
    @discardableResult public mutating func record(_ ip: UInt32, sample: PingSample, state: State, interval: Double) -> Bool {
        let t = sample.t
        var fresh = true
        if let last = spans[ip]?.last {
            let dt = t.timeIntervalSince(last.end)
            guard dt > 0 else { return false }
            if continuing.contains(ip), dt <= interval * 1.5 {
                let i = spans[ip]!.count - 1
                spans[ip]![i].end = t
                fresh = last.state != state
            }
        }
        if blocks == nil { blocks = [:] }
        if blocks?[ip]?.last?.canAppend(t, interval) != true {
            blocks?[ip, default: []].append(SampleBlock(start: t, interval: interval))
        }
        if let index = blocks?[ip]?.indices.last { blocks?[ip]?[index].append(sample) }
        continuing.insert(ip)
        if fresh {
            spans[ip, default: []].append(Span(start: t, end: t, state: state, count: 0, replies: 0, sum: 0, precise: true))
        }
        let i = spans[ip]!.count - 1
        spans[ip]![i].count += 1
        if let value = sample.rtt {
            spans[ip]![i].replies += 1
            spans[ip]![i].sum += value
        }
        return fresh && state == .down
    }

    public func groups(in range: DateInterval) -> [Group] {
        var events: [Outage] = []
        for (ip, list) in spans {
            for (i, span) in list.enumerated() where span.state == .down && span.end >= range.start && span.start <= range.end {
                let recovered = i + 1 < list.count && list[i+1].start == span.end && list[i+1].state != .down
                events.append(Outage(ip: ip, start: span.start, end: span.end, recovered: recovered))
            }
        }
        var groups: [Group] = []
        for event in events.sorted(by: { $0.start < $1.start }) {
            if let last = groups.last, event.start.timeIntervalSince(last.id) <= Self.groupWindow {
                groups[groups.count - 1].members.append(event)
            } else {
                groups.append(Group(id: event.start, members: [event]))
            }
        }
        return groups.reversed()
    }

    public static let groupWindow: TimeInterval = 5

    public mutating func trim(before cutoff: Date) {
        for ip in Array(spans.keys) {
            if let firstBlock = blocks?[ip]?.first, firstBlock.start < cutoff {
                blocks?[ip]?.removeAll { $0.last < cutoff }
                if let first = blocks?[ip]?.first, first.start < cutoff {
                    blocks?[ip]?[0] = first.trimmed(before: cutoff)
                }
                if blocks?[ip]?.isEmpty == true { blocks?[ip] = nil }
            }
            spans[ip]?.removeAll { $0.end < cutoff }
            guard let first = spans[ip]?.first else {
                spans[ip] = nil
                continuing.remove(ip)
                continue
            }
            if first.start < cutoff {
                // 跨越保留期限的區段只保留時間範圍，不延用過期統計。
                spans[ip]![0] = Span(start: cutoff, end: first.end, state: first.state, count: 0, replies: 0, sum: 0, precise: first.precise)
            }
        }
        routes.removeAll { $0.time < cutoff }
        notes.removeAll { $0.time < cutoff }
        breaks.removeAll { $0.time < cutoff }
    }
}

/// 限定同一案場與同一輪的通知，清空後不重送。
public struct QualityBatch: Sendable {
    public private(set) var ips: Set<UInt32> = []
    public init() {}
    public mutating func add(_ ip: UInt32, enabled: Set<UInt32>) -> Bool {
        guard enabled.contains(ip) else { return false }
        let first = ips.isEmpty
        ips.insert(ip)
        return first
    }
    public mutating func drain(enabled: Set<UInt32>) -> [UInt32] {
        defer { ips.removeAll() }
        return ips.intersection(enabled).sorted()
    }
}
