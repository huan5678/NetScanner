import Foundation

public enum AlertSource: String, Codable, CaseIterable, Sendable {
    case ping = "Ping", snmp = "SNMP", modbus = "Modbus", ntp = "NTP", tls = "TLS", http = "HTTP", dns = "DNS", wifi = "Wi-Fi"
}

public enum AlertSeverity: Int, Codable, CaseIterable, Sendable {
    case info, warning, critical
    public var title: String {
        switch self {
        case .info: String(localized:"一般")
        case .warning: String(localized:"警告")
        case .critical: String(localized:"重大")
        }
    }
}

public struct AlertRule: Codable, Equatable, Sendable {
    public var severity = AlertSeverity.warning
    public var delay = 0
    public var recovery = 2
    public var notifications = false
    public init() {}
    public var valid: Bool { (0...3600).contains(delay) && (1...20).contains(recovery) }
}

public enum AlertState: String, CaseIterable, Codable, Sendable {
    case pending, active, processing, recovering, recovered, closed
    public var title: String {
        switch self {
        case .pending: String(localized:"待觸發")
        case .active: String(localized:"已觸發")
        case .processing: String(localized:"處理中")
        case .recovering: String(localized:"待恢復")
        case .recovered: String(localized:"已恢復")
        case .closed: String(localized:"已結案")
        }
    }
    public var unresolved: Bool { self != .closed && self != .recovered }
}

public enum AlertSilence: String, Codable, Sendable {
    case none, maintenance, upstream, snooze
    public var title: String {
        switch self {
        case .none: ""
        case .maintenance: String(localized:"維護靜音")
        case .upstream: String(localized:"已確認上游異常")
        case .snooze: String(localized:"暫緩通知")
        }
    }
}

public struct AlertSignal: Sendable {
    public let source: AlertSource
    public let key: String
    public let target: String
    public let ip: UInt32?
    public let time: Date
    public let unhealthy: Bool
    public let detail: String
    public let interval: Double

    public init(_ source: AlertSource, key: String, target: String, ip: UInt32? = nil, at time: Date,
                unhealthy: Bool, detail: String, interval: Double) {
        self.source = source
        self.key = source.rawValue + "/" + key
        self.target = target
        self.ip = ip
        self.time = time
        self.unhealthy = unhealthy
        self.detail = detail
        self.interval = interval
    }
}

public struct AlertEvent: Codable, Sendable, Identifiable, Equatable {
    public struct Step: Codable, Sendable, Identifiable, Equatable {
        public let id: UUID
        public let date: Date
        public let state: AlertState
        public let silence: AlertSilence
        public let detail: String
    }
    public let id: UUID
    public let key: String
    public let source: AlertSource
    public let target: String
    public let ip: UInt32?
    public let rule: AlertRule
    public fileprivate(set) var state: AlertState
    public fileprivate(set) var history: [Step] = []
    public fileprivate(set) var snoozedUntil: Date?
    public fileprivate(set) var acknowledged = false
    public fileprivate(set) var goodReadings = 0
    public fileprivate(set) var notified = false
    public fileprivate(set) var lastSignal: Date
    public var started: Date { history.first?.date ?? lastSignal }
    public var silence: AlertSilence { history.last?.silence ?? .none }
    public var needsAttention: Bool { state.unresolved && state != .pending && !acknowledged }

    fileprivate mutating func log(_ phase: AlertState, at time: Date, silence: AlertSilence, _ text: String) {
        state = phase
        history.append(Step(id:UUID(),date:time,state:phase,silence:silence,detail:String(text.prefix(500))))
    }
}

public struct AlertJournal: Sendable, Codable, Equatable {
    public private(set) var events: [AlertEvent] = []
    private var rules: [AlertSource:AlertRule] = [:]
    public init() {}
    public var outstanding: Int { events.filter(\.needsAttention).count }
    public func rule(for source: AlertSource) -> AlertRule { rules[source] ?? AlertRule() }
    public mutating func set(_ rule: AlertRule, for source: AlertSource) throws {
        guard rule.valid else { throw CocoaError(.fileReadCorruptFile) }
        rules[source] = rule
    }
    public func open(_ key: String) -> AlertEvent? { events.first { $0.key == key && $0.state.unresolved } }

    /// Suppression changes the delivery decision only. The event and its transitions remain visible.
    /// Recovery requires consecutive good observations. An unknown or skipped reading never counts.
    @discardableResult public mutating func observe(_ signal: AlertSignal, maintenance: Bool = false,
                  upstreamDown: Bool = false, discontinuity: Bool = false) -> Bool {
        let time = signal.time
        let index = events.firstIndex { $0.key == signal.key }
        if let index, events[index].lastSignal >= time { return false }
        let current = index.flatMap { events[$0].state.unresolved ? events[$0] : nil }
        guard current != nil || signal.unhealthy else { return false }
        let rule = current?.rule ?? rule(for:signal.source)
        var event = current ?? AlertEvent(id:UUID(),key:signal.key,source:signal.source,target:signal.target,ip:signal.ip,
                                          rule:rule,state:.pending,lastSignal:time)
        let muted: AlertSilence
        if let until = event.snoozedUntil, until > time { muted = .snooze }
        else if maintenance { muted = .maintenance }
        else if upstreamDown && rule.severity != .critical { muted = .upstream }
        else { muted = .none }
        var notify = false
        if signal.unhealthy {
            event.goodReadings = 0
            if event.state == .pending && (current == nil || discontinuity) {
                event.log(.pending,at:time,silence:muted,signal.detail)
            }
            let stillWaiting = event.state == .pending && time.timeIntervalSince(event.history.last?.date ?? time) < Double(rule.delay)
            if !stillWaiting {
                let state: AlertState = event.acknowledged ? .processing : .active
                if event.state != state || event.silence != muted {
                    event.log(state,at:time,silence:muted,signal.detail)
                }
                if !event.acknowledged && !event.notified && muted == .none {
                    event.notified = true
                    notify = true
                }
            }
        } else if event.state == .pending {
            event.log(.closed,at:time,silence:muted,signal.detail)
        } else {
            event.goodReadings = discontinuity ? 1 : event.goodReadings + 1
            if event.goodReadings >= rule.recovery {
                event.log(.recovered,at:time,silence:muted,signal.detail)
            } else if event.state != .recovering {
                event.log(.recovering,at:time,silence:muted,signal.detail)
            }
        }
        guard current != event else { return false }
        event.lastSignal = time
        if let index, current != nil { events[index] = event }
        else { events.insert(event,at:0) }
        return notify
    }

    public mutating func acknowledge(_ id: UUID, note: String, at time: Date) {
        guard let i = events.firstIndex(where:{ $0.id == id }), events[i].needsAttention,
              !note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        events[i].acknowledged = true
        let phase: AlertState = events[i].state == .recovering ? .recovering : .processing
        let silence = events[i].silence
        events[i].log(phase,at:time,silence:silence,note)
    }

    public mutating func snooze(_ id: UUID, until: Date?, at time: Date) {
        guard let i = events.firstIndex(where:{ $0.id == id }), events[i].state.unresolved else { return }
        events[i].snoozedUntil = until
        events[i].notified = false
        let phase = events[i].state
        events[i].log(phase,at:time,silence:until == nil ? .none : .snooze,until?.formatted() ?? "")
    }

    public mutating func close(_ id: UUID, note: String, at time: Date) {
        guard let i = events.firstIndex(where:{ $0.id == id }), events[i].state == .recovered else { return }
        events[i].log(.closed,at:time,silence:.none,note)
    }
}

extension TopologyGraph {
    /// One confirmed edge to a known, currently failed parent. Ambiguity always leaves notifications on.
    public func suppresses(_ device: UUID, failed: Set<UUID>) -> Bool {
        let parents = wires.filter { $0.target == device }
        guard parents.count == 1, let edge = parents.first, states[edge.id] == .verified,
              edge.target != edge.port.device, failed.contains(edge.port.device) else { return false }
        return true
    }
}
