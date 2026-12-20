import Foundation
import Observation

public enum SiteMode: String, CaseIterable, Sendable {
    case normal, readOnly, offline

    public var title: String {
        switch self {
        case .normal: String(localized: "一般")
        case .readOnly: String(localized: "工控唯讀")
        case .offline: String(localized: "離線檢視")
        }
    }

    public var detail: String {
        switch self {
        case .normal: String(localized: "每次寫入前都要確認。")
        case .readOnly: String(localized: "可讀取與輪詢，禁止寫入及喚醒。")
        case .offline: String(localized: "僅檢視本機資料，不向設備發出請求。")
        }
    }
}

/// 同一時間只有一個生效案場。背景傳輸與主執行緒共用同一把鎖，
/// 只保護授權判定與送出，不在等待設備回應時持鎖。
public final class DeviceGate: @unchecked Sendable {
    static let shared = DeviceGate()
    private let lock = NSLock()
    private var mode = SiteMode.normal
    private var deadline: ContinuousClock.Instant?
    private var generation = UUID()
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) { self.now = now }

    func configure(_ mode: SiteMode, until: ContinuousClock.Instant? = nil) {
        lock.withLock {
            self.mode = mode
            deadline = until
            generation = UUID()
        }
    }

    public var online: Bool { lock.withLock { mode != .offline } }
    /// A pending read must not resume under the next site's policy.
    var readPermit: UUID? { lock.withLock { mode == .offline ? nil : generation } }

    func ifCurrent(_ permit: UUID, perform: () -> Void) -> Bool {
        lock.withLock {
            guard mode != .offline, generation == permit else { return false }
            perform()
            return true
        }
    }

    private var writable: Bool { mode == .normal || (mode == .readOnly && deadline.map { now() < $0 } == true) }
    public var ticket: UUID? { lock.withLock { writable ? generation : nil } }

    /// 供已有錯誤回傳慣例的非 Modbus 傳輸使用。
    @discardableResult func ifOnline<T>(_ action: () -> T) -> T? {
        lock.withLock { mode == .offline ? nil : action() }
    }

    func check(_ write: Bool, ticket: UUID?) throws {
        try perform(write, ticket: ticket) {}
    }

    func perform<T>(_ write: Bool, ticket: UUID?, _ action: () throws -> T) throws -> T {
        try lock.withLock {
            guard mode != .offline, !write || (ticket == generation && writable) else {
                throw ModbusError.invalid(String(localized: "案場政策已限制此操作。"))
            }
            return try action()
        }
    }
}

@MainActor @Observable public final class SitePolicy {
    public enum Action: String, Codable {
        case normal, readOnly, offline, grant, revoke, expire, single, multiple, wake
    }
    public enum Result: String, Codable { case success, failure, denied }
    public struct Entry: Codable {
        public let time: Date
        public let site: String
        public let action: Action
        public let result: Result
    }

    public let gate: DeviceGate
    public private(set) var mode: SiteMode
    public private(set) var seconds = 0
    public private(set) var revision = UUID()
    public private(set) var entries: [Entry]
    public var temporary: Bool { seconds > 0 }
    public var canWrite: Bool {
        _ = revision
        return !retired && gate.ticket != nil
    }
    public var siteID: String { site.id }
    public var online: Bool { !retired && mode != .offline }
    private var retired = false
    private let site: Site
    private let defaults: UserDefaults
    private var timer: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?

    init(site: Site, defaults: UserDefaults, gate: DeviceGate) {
        self.site = site
        self.defaults = defaults
        self.gate = gate
        let saved = defaults.string(forKey: site.key("policy.mode"))
        mode = saved.map { SiteMode(rawValue: $0) ?? .offline } ?? .normal
        entries = defaults.data(forKey: site.key("policy.log")).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        gate.configure(mode)
    }

    public func record(_ action: Action, _ result: Result) {
        if retired, let data = defaults.data(forKey: site.key("policy.log")),
           let recent = try? JSONDecoder().decode([Entry].self, from: data) {
            // 已送出的寫入可能在切換案場後才回覆，不能覆蓋較新的紀錄。
            entries = recent
        }
        entries.insert(Entry(time: Date(), site: site.id, action: action, result: result), at: 0)
        entries = Array(entries.prefix(100))
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: site.key("policy.log")) }
    }

    public func set(_ next: SiteMode) {
        guard !retired, next != mode else { return }
        revoke()
        mode = next
        reset()
        defaults.set(next.rawValue, forKey: site.key("policy.mode"))
        record(next == .normal ? .normal : next == .offline ? .offline : .readOnly, .success)
    }

    public func grant() {
        guard !retired, mode == .readOnly, !temporary else { return }
        deadline = ContinuousClock.now.advanced(by: .seconds(300))
        gate.configure(mode, until: deadline)
        seconds = 300
        revision = UUID()
        record(.grant, .success)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let deadline else { return }
                let remaining = ContinuousClock.now.duration(to: deadline)
                if remaining <= .zero { reset(); record(.expire, .success); return }
                seconds = Int(remaining.components.seconds) + 1
            }
        }
    }

    private func reset() {
        gate.configure(retired ? .offline : mode)
        timer?.cancel()
        timer = nil
        seconds = 0
        deadline = nil
        revision = UUID()
    }

    public func revoke() {
        guard temporary else { return }
        reset()
        record(.revoke, .success)
    }

    func retire() {
        retired = true
        if temporary { revoke() } else { reset() }
    }
}
