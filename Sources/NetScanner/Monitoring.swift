import AppKit
import ScannerCore
import SwiftUI
import UserNotifications

/// App 存活期間只維護一個案場的取樣器。關閉視窗後選單列仍使用這個實例。
@MainActor @Observable final class Monitoring {
    static let shared = Monitoring()
    var quality = QualityModel(site: SiteCatalog.shared.current)
    var requested = false
    let routes = RoutesModel()

    func change(to site: Site) {
        quality.stopMonitoring()
        quality = QualityModel(site: site)
        if let network = routes.network { quality.routeChanged(network.key.replacingOccurrences(of: "|", with: " · ")) }
        requested = false
    }
}

@MainActor @Observable final class QualityModel {
    static let keep: TimeInterval = 1800
    static let span: TimeInterval = 300
    let site: Site
    var targets: [UInt32] = []
    var names: [UInt32: String] = [:]
    var samples: [UInt32: [PingSample]] = [:]
    var interval: Double = 1 { didSet { monitor?.set(interval: interval) } }
    var paused = false
    var sleeping = false
    var selected: UInt32?
    var now = Date()
    var page = 1
    var settings = false
    #if QA
    var previewMenu = false
    #endif
    var duration = 3600
    var history: QualityHistory
    var denied = false
    var error = ""
    var alerts: Set<UInt32> {
        didSet { UserDefaults.standard.set(alerts.map(IPv4.string), forKey: site.key("quality.alerts")) }
    }
    var days: Int {
        didSet {
            UserDefaults.standard.set(days, forKey: site.key("quality.days"))
            flush()
        }
    }
    private var seeded = false
    private var retired = false
    private var frozen = false
    private var unreadable = false
    private var generation = UUID()
    private var batch = QualityBatch()
    private var lastRoute = ""
    private var currentRound: [UInt32:Date] = [:]
    private var lastSave = Date()
    private let file: URL
    @ObservationIgnored private var monitor: PingMonitor?
    @ObservationIgnored private var notice: Task<Void,Never>?
    @ObservationIgnored private var clock: Task<Void,Never>?
    @ObservationIgnored private static let disk = DispatchQueue(label: "NetScanner.qualityHistory", qos: .utility)

    init(site: Site) {
        self.site = site
        let prefs = UserDefaults.standard
        let retention = prefs.integer(forKey: site.key("quality.days"))
        days = [7,30,90].contains(retention) ? retention : 30
        alerts = Set((prefs.stringArray(forKey: site.key("quality.alerts")) ?? []).compactMap { IPv4.parse($0) })
        #if QA
        let base = QARunner.snapshotFolder
        #else
        let base = URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "NetScanner")
        #endif
        let url = base.appendingPathComponent("Quality").appendingPathComponent(site.id + ".json")
        file = url
        let loaded = Self.disk.sync { () -> QualityHistory? in
            return try? QualityHistory.load(from: url)
        }
        history = loaded ?? QualityHistory()
        if loaded != nil {
            if history.breaks.last?.gap == .inactive {
                history.interrupt(String(localized: "未取樣"), at: Date())
            }
            flush()
        }
        if FileManager.default.fileExists(atPath: url.path), loaded == nil {
            error = String(localized: "無法讀取監測歷史")
            unreadable = true
        }
    }

    func loadDemo(_ data: [UInt32: [PingSample]], now: Date) {
        halt()
        frozen = true
        seeded = true
        page = 0
        targets = data.keys.sorted()
        samples = data
        self.now = now
    }

    func open(defaults: [UInt32]) {
        if !seeded { seeded = true; if targets.isEmpty { targets = Array(Set(defaults)).sorted() } }
        start()
    }

    func add(_ ip: UInt32) {
        seeded = true
        if !targets.contains(ip) { targets.append(ip) }
        selected = ip
        page = 0
        start()
    }

    func remove(_ ip: UInt32) {
        targets.removeAll { $0 == ip }
        alerts.remove(ip)
        samples[ip] = nil
        currentRound[ip] = nil
        history.interrupt(String(localized: "停止監測這台"), at: Date(), ip: ip)
        if selected == ip { selected = nil }
        monitor?.set(targets: targets)
        if targets.isEmpty { halt() }
        flush()
    }

    private func halt() {
        generation = UUID()
        notice?.cancel()
        notice = nil
        batch = QualityBatch()
        monitor?.stop()
        monitor = nil
    }

    func stopMonitoring(quitting: Bool = false) {
        guard !retired else { return }
        let monitorWasActive = monitor != nil
        halt()
        clock?.cancel()
        if monitorWasActive || !history.spans.isEmpty {
            history.interrupt(String(localized: "監測結束"), at: Date(), gap: quitting ? .inactive : .unsampled)
        }
        flush(sync: true)
        retired = true
        targets = []
        samples = [:]
    }

    func suspend(sleep: Bool) {
        guard !retired, !paused, !sleeping else { return }
        if sleep { sleeping = true } else { paused = true }
        halt()
        if !targets.isEmpty {
            history.interrupt(sleep ? String(localized: "Mac 休眠") : String(localized: "已暫停"), at: Date(), gap: sleep ? .sleep : .pause)
            flush(sync: true)
        }
    }

    func resume(sleep: Bool) {
        guard !retired, sleep ? sleeping : paused else { return }
        guard online else {
            if sleep { sleeping = false; paused = true }
            return
        }
        if sleep { sleeping = false } else { paused = false }
        currentRound = [:]
        now = Date()
        if !targets.isEmpty { history.interrupt(String(localized: "恢復監測"), at: now) }
        start()
    }

    func togglePause() {
        if paused { resume(sleep: false) } else { suspend(sleep: false) }
    }

    var online: Bool { site.id == SiteCatalog.shared.currentID && SiteCatalog.shared.policy.online }

    private func start() {
        guard !retired, !frozen else { return }
        guard online else { paused = true; return }
        if clock == nil {
            clock = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self else { return }
                    now = Date()
                    if now.timeIntervalSince(lastSave) >= 3600 { flush() }
                }
            }
        }
        guard !targets.isEmpty, !paused, !sleeping else { return }
        if monitor == nil {
            let ticket = generation
            monitor = PingMonitor(interval: interval) { [weak self] ip, sample in
                Task { @MainActor [weak self] in
                    guard let self, ticket == self.generation, self.site.id == SiteCatalog.shared.currentID else { return }
                    self.record(ip, sample)
                }
            }
            if !lastRoute.isEmpty { history.route(lastRoute, at: Date()) }
        }
        monitor?.set(targets: targets)
        monitor?.start()
    }

    func routeChanged(_ value: String) {
        lastRoute = value
        guard !retired, monitor != nil else { return }
        history.route(value, at: Date())
        flush()
    }

    func record(_ ip: UInt32, _ s: PingSample) {
        guard !paused, !sleeping, !retired, targets.contains(ip) else { return }
        let interval = s.interval ?? self.interval
        if let last = samples[ip]?.last {
            guard s.t > last.t else { return }
            if s.t.timeIntervalSince(last.t) > interval * 1.5 { currentRound[ip] = nil }
        }
        if currentRound[ip] == nil { currentRound[ip] = s.t }
        samples[ip, default: []].append(s)
        if let i = samples[ip]?.firstIndex(where: { s.t.timeIntervalSince($0.t) <= Self.keep }), i > 0 {
            samples[ip]?.removeFirst(i)
        }
        now = max(now, s.t)
        let state = stateForSamples(ip)
        let entered = history.record(ip, sample: s, state: state, interval: interval)
        if entered { enqueue(ip) }
        if entered || now.timeIntervalSince(lastSave) >= 20 { flush() }
    }

    func window(_ ip: UInt32) -> [PingSample] {
        (samples[ip] ?? []).filter { now.timeIntervalSince($0.t) <= Self.span }
    }

    private func stateForSamples(_ ip: UInt32) -> QualityHistory.State {
        let w = window(ip).filter { $0.t >= (currentRound[ip] ?? .distantPast) }
        // 5 秒間隔的第三個樣本在 10 秒邊界，須納入判定。
        if interval == 5, w.count >= 3, w.suffix(3).allSatisfy({ $0.rtt == nil }) { return .down }
        switch PingHealth.of(w, now: w.last?.t ?? now) {
        case .ok: return .ok
        case .warn: return .warn
        case .down: return .down
        }
    }

    func status(_ ip: UInt32) -> QualityHistory.State? {
        guard !paused, !sleeping, frozen || currentRound[ip] != nil, let t = samples[ip]?.last?.t,
              now.timeIntervalSince(t) <= interval + 3 else { return nil }
        return stateForSamples(ip)
    }

    var problemCount: Int { targets.filter { status($0).map { $0 != .ok } ?? false }.count }
    var down: [UInt32] { targets.filter { status($0) == .down } }

    func authorize() {
        #if !QA
        guard Bundle.main.bundleIdentifier != nil else { denied = true; return }
        _ = RouteNotifier.shared
        Task {
            let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert,.sound])
            denied = allowed != true
        }
        #endif
    }

    func checkPermission() {
        #if !QA
        guard Bundle.main.bundleIdentifier != nil, !alerts.isEmpty else { return }
        Task { denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied }
        #endif
    }

    private func enqueue(_ ip: UInt32) {
        #if !QA
        guard batch.add(ip, enabled: alerts) else { return }
        let ticket = generation
        notice = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(QualityHistory.groupWindow)) } catch { return }
            guard let self, ticket == generation, site.id == SiteCatalog.shared.currentID else { return }
            let group = batch.drain(enabled: alerts)
            guard !group.isEmpty, !denied, Bundle.main.bundleIdentifier != nil else { return }
            let content = UNMutableNotificationContent()
            content.title = SiteCatalog.shared.current.name + " · " + String(localized: "\(group.count) 台失聯")
            content.body = group.map { ip in
                (self.names[ip] ?? IPv4.string(ip)) + " · " + qualityText(self.status(ip))
            }.joined(separator: "、")
            content.userInfo = ["qualitySite": site.id]
            content.sound = .default
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
            catch { self.error = error.localizedDescription }
        }
        #endif
    }

    func flush(sync: Bool = false) {
        guard !retired, !frozen, !unreadable else { return }
        lastSave = Date()
        history.trim(before: lastSave.addingTimeInterval(-Double(days) * 86400))
        let snapshot = history, url = file
        let write: @Sendable () -> Void = { [weak self] in
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try snapshot.save(to: url)
            } catch {
                Task { @MainActor [weak self] in self?.error = error.localizedDescription }
            }
        }
        if sync { Self.disk.sync(execute: write) } else { Self.disk.async(execute: write) }
    }

    func clear() {
        halt()
        history = QualityHistory()
        currentRound = [:]
        unreadable = false
        error = ""
        samples = [:]
        flush(sync: true)
        start()
    }
}
