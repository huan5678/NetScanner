import Foundation

public struct SmartGroup: Identifiable, Equatable, Codable, Sendable {
    public var id = UUID()
    public var name = ""
    public var tag = ""
    public var location = ""
    public var category = ""
    public var important = false
    public var noAsset = false
    public var recentIssue = false
    public var acceptance: InspectionStatus?
    public init() {}

    public func matches(_ details: DeviceDetails, recent: Bool, results: Set<InspectionStatus>) -> Bool {
        (tag.isEmpty || details.tags.contains { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) &&
        (location.isEmpty || details.location.localizedCaseInsensitiveContains(location)) &&
        (category.isEmpty || (details.category ?? "").localizedCaseInsensitiveContains(category)) &&
        (!important || details.important == true) && (!noAsset || details.assetID.isEmpty) &&
        (!recentIssue || recent) && (acceptance.map(results.contains) ?? true)
    }
}

public enum MaintenanceMode: String, Codable, Sendable {
    case mute, pause
    public var title: String {
        self == .mute ? String(localized: "維護靜音") : String(localized: "暫停監測")
    }
}

public struct MaintenanceWindow: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let targets: Set<UInt32>
    public let start: Date
    public let end: Date
    public let mode: MaintenanceMode
    public let reason: String
    public private(set) var cancelled: Date?
    public var until: Date { min(cancelled ?? end, end) }
    public var valid: Bool { !targets.isEmpty && start < end && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public init(targets: Set<UInt32>, start: Date, end: Date, mode: MaintenanceMode, reason: String) {
        id = UUID()
        self.targets = targets
        self.start = start
        self.end = end
        self.mode = mode
        self.reason = reason
    }
    public func contains(_ t: Date) -> Bool { t >= start && t < until }
    mutating func cancel(_ now: Date) {
        guard cancelled == nil, now < end else { return }
        cancelled = now
    }
}

public struct MaintenanceSchedule: Codable, Sendable, Equatable {
    public var groups: [SmartGroup] = []
    public private(set) var windows: [MaintenanceWindow] = []
    public private(set) var active: [UInt32: MaintenanceMode] = [:]
    private var awaiting: [UInt32: Date] = [:]

    public init() {}

    public mutating func add(_ window: MaintenanceWindow) throws {
        guard window.valid, !windows.contains(where: { $0.id == window.id }) else { throw CocoaError(.fileReadCorruptFile) }
        windows.append(window)
    }

    public mutating func cancel(_ id: UUID, at now: Date) {
        if let i = windows.firstIndex(where: { $0.id == id }) { windows[i].cancel(now) }
    }

    public func mode(_ ip: UInt32, at time: Date) -> MaintenanceMode? {
        var result: MaintenanceMode?
        for window in windows where window.targets.contains(ip) && window.contains(time) {
            if window.mode == .pause { return .pause }
            result = .mute
        }
        return result
    }

    /// Track the union of all overlapping windows. Pause takes precedence over mute.
    /// After sleep or restart, wait for fresh evidence instead of notifying on a stale outage.
    public mutating func advance(to time: Date, enabled: Set<UInt32>) -> Set<UInt32> {
        var next: [UInt32: MaintenanceMode] = [:]
        for w in windows where w.contains(time) {
            for ip in w.targets where next[ip] != .pause { next[ip] = w.mode }
        }
        let changed = Set(active.keys).union(next.keys).filter { active[$0] != next[$0] }
        for ip in changed {
            if next[ip] == nil && enabled.contains(ip) {
                awaiting[ip] = windows.filter { $0.targets.contains(ip) && $0.start < $0.until && $0.until <= time }
                    .map(\.until).max() ?? time
            } else { awaiting[ip] = nil }
        }
        if !changed.isEmpty { active = next }
        return changed
    }

    public func monitored(_ targets: [UInt32]) -> [UInt32] { targets.filter { active[$0] != .pause } }

    /// Return true once per finished maintenance period and only for a confirmed outage.
    public mutating func reminder(_ ip: UInt32, sample: PingSample, down: Bool, enabled: Set<UInt32>) -> Bool {
        guard let ended = awaiting[ip], active[ip] == nil, sample.t >= ended else { return false }
        guard enabled.contains(ip), sample.rtt == nil else { awaiting[ip] = nil; return false }
        guard down else { return false }
        awaiting[ip] = nil
        return true
    }

    public func waiting(_ ip: UInt32) -> Bool { awaiting[ip] != nil }

    public mutating func forget(_ ip: UInt32) { awaiting[ip] = nil }
}
