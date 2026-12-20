import AppKit
import Carbon
import ScannerCore
import SwiftUI

@main
struct NetScannerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage("qualityMenu") private var menuEnabled = false
    var body: some Scene {
        Window("NetScanner", id: "main") { ContentView() }
            .commands {
                AppCommands()
                CommandGroup(after: .appInfo) {
                    Button("檢查更新…") { Task { await Updater.shared.check(userInitiated: true) } }
                }
            }
        MenuBarExtra(isInserted: $menuEnabled) {
            QualityMenu(model: Monitoring.shared.quality)
        } label: {
            QualityMenuLabel(model: Monitoring.shared.quality)
        }.menuBarExtraStyle(.window)
        Settings { SettingsView() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    // 讓 `swift run`（非 .app）也能出現在 Dock 並取得焦點
    func applicationDidFinishLaunching(_: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    @objc private func sleeping() { Monitoring.shared.quality.suspend(sleep: true) }
    @objc private func waking() { Monitoring.shared.quality.resume(sleep: true) }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "qualityMenu")
    }
    func applicationWillTerminate(_: Notification) { SiteCatalog.shared.policy.revoke(); Monitoring.shared.quality.stopMonitoring(quitting: true); RomanInput.restore() }
}

/// 我的最愛：key 為 `ScanHost.favoriteKey`（MAC，沒有才用 IP），存最後一次看到的主機資料到 UserDefaults
enum Favorites {
    static func load(_ site: Site) -> [String: ScanHost] {
        guard let d = UserDefaults.standard.data(forKey: site.key("favorites")),
              let list = try? JSONDecoder().decode([ScanHost].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.favoriteKey, $0) }, uniquingKeysWith: { a, _ in a })
    }
    static func save(_ favs: [String: ScanHost], site: Site) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(favs.values)), forKey: site.key("favorites"))
    }
}

/// 網段／port 等欄位只允許英數輸入法（搜尋欄不限制，才能用中文過濾）。
/// 注音等輸入法會把打的字留在「組字中」，第一次按 Enter 只會送出組字，要按第二次才開始掃描。
/// 切成英數時記住原本的輸入法；離開欄位、App 進入背景或結束時換回去，避免使用者被留在英文。
enum RomanInput {
    private static var saved: TISInputSource?
    /// 目前被限制的 field editor。解除時一定要清掉它的限制：
    /// 否則 App 回到前景時系統會先自動切成英數，接著記下的「原本輸入法」就變成英數。
    private static weak var restricted: NSTextView?

    /// 依目前焦點決定要不要限制。焦點改變、視窗成為／不再是 key window、App 進入背景時呼叫。
    static func update(restrict: Bool) {
        // 等焦點真正移到新欄位（共用的 field editor）後再判斷
        DispatchQueue.main.async {
            let editor = NSApp.isActive ? NSApp.keyWindow?.firstResponder as? NSTextView : nil
            if restrict, let editor, !(editor.delegate is NSSearchField) {
                if saved == nil { saved = TISCopyCurrentKeyboardInputSource().takeRetainedValue() }
                editor.inputContext?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
                restricted = editor
            } else {
                restore()
            }
        }
    }

    /// 解除限制並換回切換前的輸入法
    static func restore() {
        restricted?.inputContext?.allowedInputSourceLocales = nil
        restricted = nil
        guard let s = saved else { return }
        saved = nil
        TISSelectInputSource(s)
    }
}

enum InputField { case range, ports }

enum SidebarItem: Hashable {
    case all, favorites, snapshots, local, routes, quality, diagnostics, report, inspections
    case replay
    case groups
    case assets
    case overview
    case delivery
    case racks
    case routines
    case incidents
    case wifi
    case alertCenter
    case services
    case certificates
    case clockHealth
    case simulator
    case labels
    case ipam
    case topology
    case dual
    case host(String)   // 主機的 favoriteKey
}

/// 整個視窗共用的狀態：網段、掃描結果、我的最愛、每台主機的步驟
@Observable @MainActor final class AppModel {
    let site: Site
    let policy = SiteCatalog.shared.policy
    let devices: DeviceDirectory
    let archive: SnapshotArchive
    let evidence: EvidenceArchive
    let inspections: InspectionBook
    let labels: SiteRecord<LabelRegister>
    let simulations: SiteRecord<[DecodeCase]>
    let clockHealth: ClockWatch
    let certificates: CertificateWatch
    let services: ServiceWatch
    let wifi: WirelessWatch
    var incidentAnchor: Date?
    var incidentDraft: IncidentCase?
    let cases: SiteRecord<[IncidentCase]>
    let racks: SiteRecord<RackLedger>
    var cableFocus: UUID?
    let deliveryTemplates: SiteRecord<[DeliveryTemplate]>
    var overviewID: UUID?
    let assets: AssetBook
    let addressHistory: AddressHistory
    let topology: TopologyBook
    var portFocus: (host: String, slot: String)?
    let metrics: MetricLibrary
    let storageBase: URL
    var reportDraft: ReportDraft?
    var reportLogo: NSImage?
    var capture: ScanSnapshot?
    var namingSnapshot = false
    var savedSnapshot: UUID?
    private(set) var retired = false
    var range: String {
        didSet { UserDefaults.standard.set(range, forKey: site.key("scanRange")) }
    }
    var portsText: String {
        didSet { UserDefaults.standard.set(portsText, forKey: site.key("scanPorts")) }
    }
    var hosts: [UInt32: ScanHost] = [:]

    let diagnostics: Diagnostics

    init(site: Site) {
        diagnostics = Diagnostics(site: site)
        self.site = site
        devices = DeviceDirectory(siteID: site.id)
        #if QA
        let base = QARunner.snapshotFolder
        #else
        let base = URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "NetScanner")
        #endif
        storageBase = base
        deliveryTemplates = SiteRecord(base: base, siteID: site.id, name: "deliveryTemplates", initial: [])
        racks = SiteRecord(base: base, siteID: site.id, name: "racks", initial: RackLedger())
        cases = SiteRecord(base: base, siteID: site.id, name: "incidents", initial: [])
        wifi = WirelessWatch(base: base, siteID: site.id)
        services = ServiceWatch(base: base, siteID: site.id)
        certificates = CertificateWatch(base: base, site: site)
        clockHealth = ClockWatch(base: base, siteID: site.id)
        simulations = SiteRecord(base: base, siteID: site.id, name: "simulation", initial: [])
        labels = SiteRecord(base: base, siteID: site.id, name: "assetLabels", initial: LabelRegister())
        metrics = MetricLibrary(siteID: site.id, base: base)
        topology = TopologyBook(site: site, base: base)
        addressHistory = AddressHistory(siteID: site.id, base: base)
        assets = AssetBook(site: site, base: base)
        inspections = InspectionBook(site: site, base: base)
        evidence = EvidenceArchive(base: base.appendingPathComponent("ReportEvidence"), siteID: site.id)
        archive = SnapshotArchive(siteID: site.id, base: base.appendingPathComponent("Snapshots"))
        range = UserDefaults.standard.string(forKey: site.key("scanRange")) ?? NetScan.localSubnet() ?? "192.168.1.1-254"
        portsText = UserDefaults.standard.string(forKey: site.key("scanPorts")) ?? ""
        favorites = Favorites.load(site)
        known = KnownDevices(keys: Set(UserDefaults.standard.stringArray(forKey: site.key("knownDevices")) ?? []))
        let quality = Monitoring.shared.quality
        quality.alertCenter.bind(self,quality:quality)
    }

    func replayInput() async throws -> ReplayInput {
        let snapshots = try await archive.load()
        guard !retired else { throw CancellationError() }
        let list = hosts.merging(Dictionary(favorites.values.map { ($0.ipValue, $0) }, uniquingKeysWith: { first,_ in first })) { live,_ in live }
        let trends: [(ModbusTrend, [Int: ModbusLabel])] = sessions.values.compactMap { session in
            guard let trend = session.modbus.trend, let origin = trend.source,
                  origin.siteID == site.id, origin.hostKey == session.modbus.labelHost else { return nil }
            return (trend, session.modbus.labels)
        }
        return ReplayInput(site: site, devices: list.values.map { SnapshotHost($0, alias: devices[$0].alias) },
                           snapshots: snapshots, history: Monitoring.shared.quality.history, evidence: try evidence.load(),
                           project: inspections.current, trends: trends)
    }

    func policyChanged() {
        for session in sessions.values {
            session.modbus.pendingWrite = nil
            session.modbus.writeArmed = false
        }
        addressHistory.stop()
        wifi.stop()
        services.stop()
        certificates.stop()
        clockHealth.stop()
        inspections.cancel()
        if !policy.online {
            diagnostics.cancel()
            scanTask?.cancel()
            wakeTask?.cancel()
            for session in sessions.values { session.stop() }
            Monitoring.shared.quality.suspend(sleep: false)
        }
    }

    func retire() {
        retired = true
        addressHistory.stop()
        wifi.stop()
        services.stop()
        certificates.retire()
        clockHealth.stop()
        inspections.cancel()
        diagnostics.cancel()
        scanTask?.cancel()
        wakeTask?.cancel()
        for session in sessions.values {
            session.stop()
            session.snmp.invalidate()
        }
        sessions.removeAll()
        deviceDraft = nil
    }

    func account(for key: String) -> String? {
        guard !retired, let h = host(for: key) else { return nil }
        return site.credentialAccount(for: key, observed: hosts[h.id])
    }

    var deviceDraft: DeviceDraft?

    func displayName(_ host: ScanHost) -> String { devices[host].name(for: host) ?? host.ip }

    func editDevice(_ host: ScanHost) {
        if deviceDraft?.matches(host) != true {
            deviceDraft = DeviceDraft(host: host, details: devices[host])
        }
    }

    var favorites: [String: ScanHost] { didSet { if !retired { Favorites.save(favorites, site: site) } } }
    /// 看過的裝置，用來標出第一次出現的主機
    private var known: KnownDevices {
        didSet { UserDefaults.standard.set(Array(known.keys), forKey: site.key("knownDevices")) }
    }
    /// 上一次完整掃描裡第一次出現的主機（favoriteKey）
    var newKeys: Set<String> = []
    var scanTask: Task<Void, Never>?
    var progress = 0.0
    var status = String(localized: "就緒")
    var error: String?
    /// 這次掃描讀不到 ARP 表（通常是沒有「區域網路」權限），畫面上提示怎麼開權限
    var arpUnavailable = false
    var hasScanned = false
    private var sessions: [String: HostSession] = [:]
    func existingSession(_ key: String) -> HostSession? { sessions[key] }

    var sortedHosts: [ScanHost] { hosts.values.sorted { $0.ipValue < $1.ipValue } }
    var openPortCount: Int { hosts.values.reduce(0) { $0 + $1.ports.count } }

    /// 手動輸入的主機（沒掃描過也能直接做 SNMP、Modbus）；重新掃描網段時保留
    private(set) var manualIPs: Set<UInt32> = []
    private(set) var unobservedManualIPs: Set<UInt32> = []
    var observedCount: Int { hosts.count - manualIPs.filter { hosts[$0] != nil && unobservedManualIPs.contains($0) }.count }

    /// 直接連到一台主機：加進主機清單，回傳打開主機頁用的 key
    func openManualHost(_ text: String) throws -> String {
        guard let ip = IPv4.parse(text.trimmingCharacters(in: .whitespaces)) else {
            throw ScanError.badRange(text)
        }
        manualIPs.insert(ip)
        if hosts[ip] == nil {
            hosts[ip] = ScanHost(ipValue: ip)
            unobservedManualIPs.insert(ip)
        }
        return hosts[ip]!.favoriteKey
    }

    /// 先找這次掃描的結果（MAC 或 IP 對上都算），找不到才用最愛裡存的上次資料
    func host(for key: String) -> ScanHost? {
        hosts.values.first { $0.favoriteKey == key || "ip:\($0.ip)" == key } ?? favorites[key]
    }

    func pointSessions(_ host: ScanHost) -> [HostSession] {
        sessions.compactMap { key, session in
            self.host(for: key)?.favoriteKey == host.favoriteKey ? session : nil
        }
    }

    /// 切換主機時保留每台的步驟結果
    func session(for key: String) -> HostSession {
        if let s = sessions[key] { return s }
        let s = HostSession(policy: policy)
        sessions[key] = s
        return s
    }

    // MARK: 我的最愛

    /// 這台主機在最愛裡的 key：先比 MAC，再比沒有 MAC 時存的 IP key
    func favoriteKey(for h: ScanHost) -> String? {
        if let mac = h.mac, favorites[mac] != nil { return mac }
        let ipKey = "ip:\(h.ip)"
        return favorites[ipKey] != nil ? ipKey : nil
    }

    func toggleFavorite(_ h: ScanHost) {
        if let k = favoriteKey(for: h) { favorites[k] = nil } else { favorites[h.favoriteKey] = h }
    }

    /// 掃描結果更新最愛（MAC 對上就算 IP 變了也更新）；這次沒拿到的欄位保留上次的值。
    /// 原本以 IP 存的最愛，一旦掃到 MAC 就改用 MAC 當 key。
    private func updateFavorite(_ h: ScanHost) {
        guard let k = favoriteKey(for: h), let old = favorites[k] else { return }
        var merged = h
        merged.name = h.name ?? old.name
        merged.mac = h.mac ?? old.mac
        merged.vendor = h.vendor ?? old.vendor
        if h.ports.isEmpty { merged.ports = old.ports }
        favorites[k] = nil
        favorites[merged.favoriteKey] = merged
    }

    // MARK: Wake-on-LAN

    struct WakeNote: Equatable { let mac: String; let text: String; let failed: Bool }
    /// 最近一次喚醒的進度
    var wakeNote: WakeNote?
    private var wakeTask: Task<Void, Never>?

    /// 掃描結果或最愛裡這個 IP 的 MAC
    func mac(forIP ip: String) -> String? {
        (hosts.values.first { $0.ip == ip && $0.mac != nil } ?? favorites.values.first { $0.ip == ip && $0.mac != nil })?.mac
    }

    /// 送喚醒封包；知道 IP 就每 5 秒 ping 一次，最多約 60 秒，看它醒了沒
    func wake(mac: String, ip: UInt32?) {
        guard !retired, policy.canWrite else {
            policy.record(.wake, .denied)
            error = String(localized: "案場政策已限制此操作。")
            return
        }
        wakeTask?.cancel()
        do {
            try WakeOnLAN.send(mac: mac)
            policy.record(.wake, .success)
        } catch {
            policy.record(.wake, .failure)
            wakeNote = WakeNote(mac: mac, text: error.localizedDescription, failed: true)
            return
        }
        guard let ip else { wakeNote = WakeNote(mac: mac, text: String(localized: "已送出喚醒封包給 \(mac)"), failed: false); return }
        let addr = IPv4.string(ip)
        wakeNote = WakeNote(mac: mac, text: String(localized: "已送出喚醒封包，等待 \(addr) 回應…"), failed: false)
        wakeTask = Task {
            for _ in 0..<12 {
                guard policy.online, !Task.isCancelled else { return }
                if await NetScan.pingSweep([ip], wait: 1.5).contains(ip) {
                    wakeNote = WakeNote(mac: mac, text: String(localized: "\(addr) 已上線"), failed: false)
                    return
                }
                try? await Task.sleep(for: .seconds(3.5))
                if Task.isCancelled { return }
            }
            wakeNote = WakeNote(mac: mac, text: String(localized: "\(addr) 60 秒內沒有回應：確認設備有開啟 Wake-on-LAN，而且跟這台 Mac 在同一個區網"), failed: true)
        }
    }

    // MARK: 掃描整個網段

    func startScan() {
        do { try scan(ips: NetScan.parseRange(range)) } catch { self.error = error.localizedDescription }
    }

    func rescanFavorites() {
        let ips = Set(favorites.values.map(\.ipValue)).sorted()
        guard !ips.isEmpty else { error = String(localized: "我的最愛是空的"); return }
        do { try scan(ips: ips, favoritesOnly: true) } catch { self.error = error.localizedDescription }
    }

    func stopScan() { scanTask?.cancel() }

    func exportCSV(_ list: [ScanHost]) {
        do {
            try saveCSV(name: "netscan.csv",
                        header: String(localized: "IP,名稱,MAC,製造商,開放 Port").components(separatedBy: ","),
                        rows: list.map { h in
                            [h.ip, h.name ?? "", h.mac ?? "", h.vendor ?? "",
                             h.ports.map { "\($0.port)/\($0.transport.rawValue) \($0.service)" }.joined(separator: "; ")]
                        })
        } catch { self.error = error.localizedDescription }
    }

    private func scan(ips: [UInt32], favoritesOnly: Bool = false) throws {
        guard policy.online, !retired, scanTask == nil else { return }
        let ports = try NetScan.parsePorts(portsText)
        error = nil
        arpUnavailable = false
        hosts = Dictionary(uniqueKeysWithValues: manualIPs.map { ($0, hosts[$0] ?? ScanHost(ipValue: $0)) })
        newKeys = []
        progress = 0
        hasScanned = true
        unobservedManualIPs = manualIPs
        capture = nil
        savedSnapshot = nil
        scanTask = Task {
            guard policy.online, !Task.isCancelled else { scanTask = nil; return }
            // 清單還有手動加入與前次保留的設備，快照只使用這次事件的最終值。
            var observed: [UInt32: ScanHost] = [:]
            for await event in NetScan.scan(ips: ips, ports: ports) {
                guard !retired, !Task.isCancelled else { break }
                switch event {
                case .host(let h):
                    observed[h.ipValue] = h
                    unobservedManualIPs.remove(h.ipValue)
                    hosts[h.ipValue] = h
                    updateFavorite(h)
                case .progress(let p, let s): progress = p; status = s
                case .arpUnavailable: arpUnavailable = true
                }
            }
            guard !retired else { return }
            finishScan(observed: Array(observed.values), ips: ips, ports: ports,
                       favoritesOnly: favoritesOnly, cancelled: Task.isCancelled)
            scanTask = nil
        }
    }

    func finishScan(observed: [ScanHost], ips: [UInt32], ports: [UInt16], favoritesOnly: Bool, cancelled: Bool) {
        let results = observed.sorted { $0.ipValue < $1.ipValue }
        capture = ScanSnapshot(siteID: site.id, targets: ips, ports: ports,
                               observed: results.map { SnapshotHost($0, alias: devices[$0].alias) },
                               favoritesOnly: favoritesOnly, cancelled: cancelled, arpUnavailable: arpUnavailable)
        if !topology.graph.wires.isEmpty { capture?.topology = topology.graph.wires }
        if let capture { assets.change { try $0.observe(capture) } }
        let links = assets.ledger.assets.compactMap(\.addressSnapshot)
        if !links.isEmpty { capture?.addressLinks = links }
        if cancelled { status = String(localized: "已停止") } else { newKeys = known.record(results) }
    }

    // MARK: 單台主機的步驟

    /// 步驟 1：只重掃這一台
    func rescan(key: String, session s: HostSession) async {
        guard let h = host(for: key) else { return }
        let ports: [UInt16]
        do { ports = try NetScan.parsePorts(s.portsText.isEmpty ? portsText : s.portsText) } catch {
            s.portState = .failed(error.localizedDescription)
            return
        }
        s.portState = .running
        let start = Date()
        var found: ScanHost?
        for await event in NetScan.scan(ips: [h.ipValue], ports: ports) {
            guard !retired, !Task.isCancelled else { return }
            if case .host(let n) = event {
                found = n
                unobservedManualIPs.remove(n.ipValue)
                hosts[n.ipValue] = n
                updateFavorite(n)
            }
        }
        if Task.isCancelled { s.portState = .failed(String(localized: "已停止")); return }
        s.portState = found.map { .done(String(localized: "\($0.ports.count) 個開放 · \(elapsed(since: start))")) }
            ?? .failed(String(localized: "主機沒有回應"))
    }

    /// 執行主機頁目前選的工具；三個工具互相獨立
    func run(key: String) {
        let s = session(for: key)
        guard policy.online, !retired, let ip = host(for: key)?.ip else { return }
        if s.step == .snmp && s.snmp.metrics.visible { return }
        if s.step == .modbus && (s.modbus.preview != nil || s.modbus.templatesOpen) { return }
        if s.step == .snmp || s.step == .traffic, !s.snmp.canUse(account: account(for: key)) {
            s.snmp.invalidate()
            error = String(localized: "設備身分未確認，暫不讀寫鑰匙圈。")
            return
        }
        s.perform { [self] in
            guard policy.online, !retired, !Task.isCancelled else { return }
            switch s.step {
            case .ports: await rescan(key: key, session: s)
            case .snmp:
                guard let h = host(for: key), h.ip == ip else { return }
                await s.snmp.run(ip: ip, account: account(for: key), device: site.key(h.favoriteKey) + "|" + ip)
            case .modbus:
                if let h = host(for: key) { s.modbus.labelHost = site.key(h.favoriteKey) }
                s.modbus.polling ? await s.modbus.poll(ip: ip) : await s.modbus.read(ip: ip)
            case .trace: await s.trace.run(ip: ip)
            case .traffic: await s.traffic.run(ip: ip, creds: s.snmp.creds, deviceKey: site.key(key))
            }
        }
    }
}

func elapsed(since start: Date) -> String {
    String(format: "%.1f s", Date().timeIntervalSince(start))
}

struct ContentView: View {
    @State private var model = AppModel(site: SiteCatalog.shared.current)
    private let catalog = SiteCatalog.shared
    @State private var showingSites = false
    @State private var selection: SidebarItem? = .all
    @State private var search = ""
    @State private var showInspector = true
    @State private var inspectorShown = true
    @State private var connecting = false
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var localRefresh = 0
    @State private var local = LocalModel()
    @State private var updater = Updater.shared
    private var routes: RoutesModel { Monitoring.shared.routes }
    private var quality: QualityModel { Monitoring.shared.quality }
    @Environment(\.openWindow) private var openWindow
    @FocusState private var focus: InputField?

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model, quality: quality, selection: $selection, search: search)
                .navigationSplitViewColumnWidth(min: 250, ideal: 250, max: 340)   // 最小＝預設寬：開設定欄時不會從左側邊欄借寬度（借了會先縮再彈回）
        } detail: {
            VStack(spacing: 0) {
                if selection == .all {
                    let matches = catalog.candidates(network: routes.network, profiles: routes.profiles)
                    if matches.contains(where: { $0.id != model.site.id }) {
                        HStack {
                            Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.accent)
                            Text("符合目前網路的案場：\(matches.count)")
                            Spacer()
                            Button("查看候選案場") { showingSites = true }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        Divider()
                    }
                }
                detail.id(model.site.id)
            }
        }
        // 設定欄掛在整個視窗（與左側邊欄、內容並列），不放在內容區裡：
        // 放在內容區時，打開設定欄要跟左側邊欄借寬度，左側會先被擠窄再彈回
        .inspector(isPresented: $inspectorShown) { hostInspectorContent }
        // 設定欄是否顯示＝使用者的偏好 × 這頁有沒有設定欄；換頁時不改動使用者的偏好
        .onChange(of: pageHasInspector, initial: true) { syncInspector() }
        .onChange(of: showInspector) { syncInspector() }
        .onChange(of: inspectorShown) { if pageHasInspector { showInspector = inspectorShown } }
        .searchable(text: $search, placement: .toolbar, prompt: searchPrompt)
        .toolbar { mainAction }
        .overlay(alignment: .topTrailing) {
            if showingSites {
                ZStack(alignment: .topTrailing) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { showingSites = false }
                    SiteSwitcher(catalog: catalog, routes: routes, model: model, presented: $showingSites)
                        .padding(.top, 6).padding(.trailing, 18)
                }
            }
        }
        .onChange(of: Monitoring.shared.alertsRequested, initial: true) {
            if Monitoring.shared.alertsRequested {
                search = ""
                selection = .alertCenter
                Monitoring.shared.alertsRequested = false
            }
        }
        .onChange(of: Monitoring.shared.requested, initial: true) {
            if Monitoring.shared.requested {
                selection = .quality
                search = ""
                Monitoring.shared.requested = false
            }
        }
        .onChange(of: model.portFocus?.slot) {
            if model.portFocus != nil { search = ""; selection = .topology }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.wifi.stop() }
        .task(id:model.site.id) {
            let owner = model
            while !Task.isCancelled && !owner.retired {
                owner.inspections.catchUp()
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)) { _ in
            model.inspections.catchUp()
        }
        .onChange(of: model.policy.revision) { model.policyChanged() }
        .onChange(of: catalog.current.profile) { routes.profile = catalog.current.profile }
        .onChange(of: catalog.currentID) {
            model.retire()
            Monitoring.shared.change(to: catalog.current)
            selection = .all
            search = ""
            focus = nil
            connecting = false
            model = AppModel(site: catalog.current)
            routes.profile = catalog.current.profile
            showingSites = false
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .frame(minWidth: 1000, minHeight: 600)
        .focusedSceneValue(\.scanCommands, commands)
        .sheet(isPresented: $model.namingSnapshot) {
            if let capture = model.capture {
                SaveSnapshot(model: model, capture: capture) {
                    search = ""
                    selection = .snapshots
                }
            }
        }
        .sheet(isPresented: $connecting) {
            ConnectHostSheet(model: model) { key in selection = .host(key) }
        }
        .sheet(isPresented: $updater.showing) { UpdateSheet(updater: updater) }
        #if !QA
        .task { updater.checkOnLaunch() }   // QA 截圖時不要跳出更新對話框
        .task {
            // 網路變化時比對路由設定檔；按通知的「套用…」打開本機路由頁並列出指令
            RouteNotifier.shared.onQuality = {
                quality.page = 2
                Monitoring.shared.requested = true
                openWindow(id: "main")
                NSApp.activate()
            }
            RouteNotifier.shared.onApply = { name in
                openWindow(id: "main")
                selection = .routes
                Task { await routes.confirm(profileNamed: name) }
            }
            routes.profile = catalog.current.profile
            if routes.watcher == nil { routes.startWatching() }
        }
        #endif
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.openSites)) { _ in showingSites = true }
        .onChange(of: columns) { QARunner.sidebarChanges += 1 }
        .task { await QARunner.runIfRequested(model: model, routes: routes, quality: quality, selection: $selection, showInspector: $showInspector, connecting: $connecting) }
        #endif
        .onChange(of: focus) { RomanInput.update(restrict: focus != nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in RomanInput.update(restrict: focus != nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in RomanInput.update(restrict: focus != nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in quality.checkPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in RomanInput.update(restrict: focus != nil) }
    }

    @ViewBuilder private var detail: some View {
        switch selection ?? .all {
        case .all: AllHostsView(model: model, search: $search, focus: $focus, connect: { connecting = true },
                                ping: { quality.add($0); selection = .quality }) { selection = .host($0) }
        case .snapshots: SnapshotsView(model: model, search: search)
        case .favorites: FavoritesView(model: model, search: search) { selection = .host($0) }
        case .local: LocalConnectionsView(model: local, search: search, refreshToken: localRefresh)
        case .routes: RoutesView(model: routes, search: search, refreshToken: localRefresh)
        case .replay: ReplayView(model: model, search: search)
        case .groups: GroupView(model: model, quality: quality, search: search)
        case .labels: AssetLabelView(model: model, search: $search, selection: $selection)
        case .simulator: SimulationView(model: model, search: search)
        case .clockHealth: ClockHealthView(model: model, search: search)
        case .certificates: CertificateView(model: model, search: search)
        case .services: ServiceHealthView(model: model, search: search)
        case .alertCenter: AlertCenterView(center: quality.alertCenter, search: search) { time in
            model.incidentAnchor = time
            search = ""
            selection = .incidents
        }
        case .wifi: WiFiView(model: model, quality: quality, search: search)
        case .incidents: IncidentView(model: model, quality: quality, search: search)
        case .routines: RoutineView(model: model, book: model.inspections, search: search, selection: $selection)
        case .racks: RackView(model: model, search: $search, selection: $selection)
        case .delivery: DeliveryView(model: model)
        case .overview: DeviceOverviewView(model: model, quality: quality, search: search, selection: $selection)
        case .assets: AssetView(model: model, search: search) { id in
            model.overviewID = id
            search = ""
            selection = .overview
        }
        case .ipam: IPAMView(model: model, search: search)
        case .topology: TopologyView(model: model, search: search, selection: $selection)
        case .dual: DualStackView(model: model, search: search)
        case .inspections: InspectionView(model: model, search: search, book: model.inspections)
        case .report: AcceptanceView(model: model, quality: quality)
        case .diagnostics: DiagnosticsView(model: model.diagnostics, site: model.site, search: search, archive: model.evidence)
        case .quality: QualityView(model: quality, app: model, search: search, openHost: { selection = .host($0) }, showAll: { selection = .all })
        case .host(let key): HostPageView(model: model, key: key, search: search, showInspector: $showInspector).id(key)
        }
    }

    private var hostKey: String? { if case .host(let k) = selection ?? .all { k } else { nil } }

    /// 設定欄直接出現／消失，不播滑入動畫：動畫過程中 macOS 會先把左側邊欄擠窄再彈回
    private func syncInspector() {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { inspectorShown = showInspector && pageHasInspector }
    }

    /// 主機頁與本機連線頁才有設定欄
    private var pageHasInspector: Bool { selection == .local || hostKey.flatMap { model.host(for: $0) } != nil }



    @ViewBuilder private var hostInspectorContent: some View {
        if selection == .local {
            LocalDetails(model: local).inspectorColumnWidth(min: 240, ideal: 280, max: 360)
        } else if let key = hostKey, let h = model.host(for: key) {
            let s = model.session(for: key)
            StepInspector(model: model, key: key, session: s, ip: h.ip,
                          editingSNMP: Binding(get: { s.editingSNMP }, set: { s.editingSNMP = $0 }))
                .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
                .id(key)
        }
    }

    /// 選單列「掃描」用的動作
    private var commands: ScanCommands {
        let page = selection ?? .all
        let hostKey: String? = if case .host(let k) = page { k } else { nil }
        let session = hostKey.map { model.session(for: $0) }
        let host = hostKey.flatMap { model.host(for: $0) }
        return ScanCommands(
            page: page,
            online: model.policy.online,
            scanning: model.scanTask != nil,
            hostBusy: session?.busy ?? false,
            decoding: session?.modbus.preview != nil,
            editingDevice: host.map { model.deviceDraft?.matches($0) == true } ?? false,
            hasHosts: !model.hosts.isEmpty && (hostKey != nil || [.all,.favorites,.local,.routes,.diagnostics,.quality].contains(page)),
            hasFavorites: !model.favorites.isEmpty,
            isFavorite: host.map { model.favoriteKey(for: $0) != nil } ?? false,
            scan: { selection = .all; model.startScan() },
            rescanFavorites: { selection = .favorites; model.rescanFavorites() },
            refreshLocal: { localRefresh += 1 },
            stop: { model.stopScan(); session?.stop() },
            run: { if let hostKey { model.run(key: hostKey) } },
            selectStep: { session?.step = $0 },
            toggleFavorite: { if let host { model.toggleFavorite(host) } },
            toggleInspector: { showInspector.toggle() },
            exportCSV: { model.exportCSV(model.sortedHosts) },
            connect: { connecting = true },
            overview: { search = ""; selection = .overview })
    }

    /// 工具列的主要動作：我的最愛是「重掃最愛」；掃描網段在「所有主機」頁上方，主機頁的執行鈕在工具切換旁
    @ToolbarContentBuilder private var mainAction: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { showingSites.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "building.2")
                    Text(verbatim: catalog.current.name).lineLimit(1).frame(maxWidth: 140)
                    if catalog.candidates(network: routes.network, profiles: routes.profiles).contains(where: { $0.id != catalog.currentID }) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.accent)
                    }
                    Image(systemName: "chevron.down").font(.caption)
                }
            }
            .help("案場工作區")
        }
        ToolbarItem(placement: .primaryAction) {
            PolicyButton(policy: model.policy).id(model.site.id)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.scanTask != nil {
                ProgressView(value: model.progress).frame(width: 90)
                    .help(model.status)
            }
            if pageHasInspector {
                Button { showInspector.toggle() } label: { Label("設定欄", systemImage: "sidebar.trailing") }
                    .help("顯示或隱藏設定欄（⌥⌘I）")
            }
            switch selection ?? .all {
            case .all, .favorites:
                if model.capture != nil {
                    Button("儲存快照", systemImage: "camera") { model.namingSnapshot = true }
                        .disabled(model.savedSnapshot != nil)
                }
                if selection == .favorites {
                    Button { model.scanTask == nil ? model.rescanFavorites() : model.stopScan() } label: {
                        Label(model.scanTask == nil ? LocalizedStringKey("重掃最愛") : "停止",
                              systemImage: model.scanTask == nil ? "arrow.clockwise" : "stop.fill")
                            .labelStyle(.titleAndIcon)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .animation(.easeOut(duration: 0.2), value: model.scanTask == nil)
                    .disabled(!model.policy.online)
                    .help("只掃我的最愛裡的主機（⇧⌘R）")
                }
            default:
                EmptyView()
            }
        }
    }

    private var searchPrompt: LocalizedStringKey {
        switch selection ?? .all {
        case .local: "過濾程式、位址、port"
        case .routes: "過濾路由表"
        case .snapshots: "搜尋設備、IP 或 MAC"
        case .diagnostics: "過濾檢查項目"
        case .quality: "過濾名稱、IP"
        case .host: "過濾這台的結果"
        default: "搜尋名稱、位置、標籤或 IP"
        }
    }

    private var title: String {
        if case .host(let key) = selection { return model.host(for: key).map { model.displayName($0) } ?? "NetScanner" }
        return ToolSection.tools.first { $0.item == (selection ?? .all) }?.title ?? "NetScanner"
    }

    private var subtitle: String {
        switch selection ?? .all {
        case .all:
            model.hosts.isEmpty ? (model.scanTask == nil ? String(localized: "尚未掃描") : model.status)
                : String(localized: "\(model.hosts.count) 台 · \(model.openPortCount) 個開放 port")
        case .favorites: String(localized: "\(model.favorites.count) 台 · 依 MAC 記住")
        case .local, .routes: ""
        case .quality: quality.paused ? String(localized: "已暫停") : String(localized: "\(quality.targets.count) 台 · 每 \(Int(quality.interval)) 秒")
        case .host(let key): model.host(for: key)?.ip ?? ""
        default: catalog.current.name
        }
    }
}

// MARK: 側邊欄

struct SidebarView: View {
    @Bindable var model: AppModel
    let quality: QualityModel
    @Binding var selection: SidebarItem?
    let search: String

    private func matches(_ h: ScanHost) -> Bool {
        model.devices[h].matches(search, host: h)
    }

    var body: some View {
            List(selection: $selection) {
                ToolNavigation(selection: selection, hosts: model.hosts.count, problems: quality.problemCount)
                let favs = model.favorites.sorted { $0.value.ipValue < $1.value.ipValue }.filter { matches($0.value) }
                if !favs.isEmpty {
                    Section("我的最愛") {
                        ForEach(favs, id: \.key) { key, saved in
                            let h = model.host(for: key) ?? saved
                            HostRow(host: h, name: model.displayName(h), starred: true).tag(SidebarItem.host(key))
                        }
                    }
                }
                // 已在「我的最愛」的主機不重複列出
                let list = model.sortedHosts.filter { matches($0) && model.favoriteKey(for: $0) == nil }
                if !list.isEmpty {
                    Section("主機 · \(list.count)") {
                        ForEach(list) { h in
                            HostRow(host: h, name: model.displayName(h), starred: false).tag(SidebarItem.host(h.favoriteKey))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            // AppKit must not reuse the old outline while a new favorites section replaces host rows.
            .id(model.favorites.isEmpty)
    }
}

/// 「所有主機」頁最上方：一行指令列，下面是網段檢查與提醒
struct CommandBar: View {
    @Bindable var model: AppModel
    @Binding var text: String
    let error: String?
    var focus: FocusState<InputField?>.Binding
    let run: () -> Void
    /// 停止打字一下子才檢查，不會打一個字就跳錯
    @State private var checked = (range: "", ports: "")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("指令")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.accent)
                    .accessibilityHidden(true)
                TextField("指令", text: $text, prompt: Text(verbatim: "scan \(model.range)"))
                    .textFieldStyle(.plain)
                    .font(Theme.mono(26, .bold))
                    .focused(focus, equals: .range)
                    .onSubmit(run)
                    .help("scan 網段 · ports 22,80 · open .10 · note .21 · snmp .30 · modbus .21 · ping .40 · wake .20 · stop；其他文字會過濾列表")
                Text(model.scanTask == nil ? "↩ 執行　⌘R 重新掃描" : "stop 停止掃描")
                    .font(Theme.mono(12))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Rectangle().fill(.primary).frame(height: 2)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Theme.accent)
            }
            preview
                .task(id: "\(model.range)\u{0}\(model.portsText)") {
                    if checked.range.isEmpty && checked.ports.isEmpty {
                        checked = (model.range, model.portsText)   // 開啟時馬上顯示
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled { checked = (model.range, model.portsText) }
                }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .animation(.easeOut(duration: 0.15), value: error)
    }

    /// 目前要掃什麼：位址與 port 數、打錯的地方、範圍太大或經過路由器的提醒
    @ViewBuilder private var preview: some View {
        let ips = Result { try NetScan.parseRange(checked.range) }
        let ports = Result { try NetScan.parsePorts(checked.ports) }
        switch (ips, ports) {
        case (.failure(let e), _), (_, .failure(let e)):
            Label(e.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(Theme.accent)
        case (.success(let i), .success(let p)):
            Text(verbatim: "\(model.range) · ")
                .font(Theme.mono(12)).foregroundStyle(.secondary)
            + Text(checked.ports.isEmpty ? "共 \(i.count) 個位址、常用 \(p.count) 個 port" : "共 \(i.count) 個位址、\(p.count) 個 port（\(checked.ports)）")
                .font(.caption).foregroundStyle(.secondary)
            if i.count > 1024 {
                Label("範圍很大，掃描可能要好幾分鐘", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.accent)
            }
            // 經過路由器或 VPN 的網段：ARP 到不了，MAC 與製造商一定是空的，先講清楚免得以為壞了
            if NetScan.hasOffLinkTargets(i, networks: NetScan.onLinkNetworks()) {
                Label("這個網段經過路由器或 VPN，拿不到 MAC 和製造商", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // ip/n 的 IP 不是網段開頭：說明實際會掃哪一段，並提供一鍵改正
            ForEach(NetScan.cidrFixes(checked.range), id: \.given) { fix in
                HStack(spacing: 8) {
                    Label("\(fix.given) 不是網段開頭，實際會掃 \(fix.network)（\(fix.first)～\(fix.last)）",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Theme.accent)
                    Button("改成 \(fix.network)") {
                        let parts = fix.given.split(separator: "/")
                        let pattern = NSRegularExpression.escapedPattern(for: String(parts[0])) + #"\s*/\s*"# + parts[1] + #"(?!\d)"#
                        model.range = model.range.replacingOccurrences(of: pattern, with: fix.network, options: .regularExpression)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

/// 巨字答案裡的一個數字；能過濾的數字可以點
struct BigStat: View {
    let value: String
    let label: LocalizedStringKey
    var selected = false
    var attention = false
    var action: (() -> Void)?

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(Theme.mono(64, .bold))
                .foregroundStyle(attention ? Theme.accent : .primary)
                .contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
            Rectangle().fill(selected ? Color.primary : .clear).frame(height: 2)
        }
        .fixedSize()
        if let action {
            Button(action: action) { content.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content
        }
    }
}

struct HostRow: View {
    let host: ScanHost
    let name: String
    let starred: Bool
    var body: some View {
        HStack {
            Label(name, systemImage: starred ? "star.fill" : "desktopcomputer")
                .lineLimit(1)
            Spacer()
            Text(verbatim: "." + (host.ip.split(separator: ".").last.map(String.init) ?? ""))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

// MARK: 所有主機

/// 巨字指令台：指令列 → 巨字答案與下一步指令 → 主機列表（見 DESIGN.md）
struct AllHostsView: View {
    enum Filter: Hashable { case all, snmp, modbus, new }

    @Bindable var model: AppModel
    @Binding var search: String
    var focus: FocusState<InputField?>.Binding
    let connect: () -> Void
    let ping: (UInt32) -> Void
    let open: (String) -> Void
    @State private var filter = Filter.all
    @State private var command = ""
    @State private var commandFilter = ""
    @State private var commandError: String?

    private func has(_ h: ScanHost, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .snmp: h.ports.contains { $0.port == 161 && $0.transport == .udp }
        case .modbus: h.ports.contains { $0.port == 502 && $0.transport == .tcp }
        case .new: model.newKeys.contains(h.favoriteKey)
        }
    }

    private var shown: [ScanHost] {
        let q = search.isEmpty ? commandFilter : search
        return model.sortedHosts.filter { h in
            has(h, filter) && (q.isEmpty || model.devices[h].matches(q, host: h, includeServices: true))
        }
    }

    private func key(_ h: ScanHost) -> String { model.favoriteKey(for: h) ?? h.favoriteKey }
    private func tail(_ h: ScanHost) -> String { "." + (h.ip.split(separator: ".").last.map(String.init) ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CommandBar(model: model, text: $command, error: commandError ?? model.error, focus: focus) { execute(command) }
            if let n = model.wakeNote {
                Text(n.text).font(.callout).foregroundStyle(n.failed ? Theme.accent : .secondary)
                    .padding(.horizontal, 20).padding(.top, 6)
            }
            if model.arpUnavailable { LocalNetworkBanner(rescan: model.startScan).padding(.top, 8) }
            // 還沒掃描過就沒有答案可給，不顯示一排 0
            if model.hasScanned || !model.hosts.isEmpty { answer } else { Spacer().frame(height: 14) }
            Divider()
            if model.hosts.isEmpty && model.scanTask == nil {
                emptyState
            } else {
                results
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: 指令

    private func execute(_ line: String) {
        commandError = nil
        do {
            let parsed = try Command.parse(line, base: model.range)
            switch parsed {
            case .scan, .ping, .open(_, .some):
                if !model.policy.online { commandError = model.policy.mode.detail; return }
            case .wake where !model.policy.canWrite:
                commandError = model.policy.mode.detail
                return
            default: break
            }
            switch parsed {
            case .scan(let range):
                if let range { model.range = range }
                commandFilter = ""
                model.startScan()
            case .ports(let ports):
                _ = try NetScan.parsePorts(ports)   // 先檢查，打錯就不改
                model.portsText = ports
            case .open(let ip, let tool):
                let key = try model.openManualHost(ip)
                if let tool {
                    model.session(for: key).step = switch tool {
                    case .ports: .ports
                    case .snmp: .snmp
                    case .modbus: .modbus
                    case .trace: .trace
                    case .traffic: .traffic
                    }
                    model.run(key: key)
                }
                open(key)
            case .stop:
                model.stopScan()
            case .note(let ip):
                guard let address = IPv4.parse(ip), let host = model.hosts[address] else {
                    commandError = String(localized: "清單中沒有這台主機，請先加入主機。")
                    return
                }
                search = ""
                commandFilter = ""
                filter = .all
                model.editDevice(host)
                focus.wrappedValue = nil
            case .ping(let ip):
                ping(IPv4.parse(ip)!)
            case .wake(let target):
                if IPv4.parse(target) != nil {
                    guard let mac = model.mac(forIP: target) else {
                        throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey:
                            String(localized: "不知道 \(target) 的 MAC：先掃描一次讓它出現在列表，或直接打 wake AA:BB:CC:DD:EE:FF")])
                    }
                    model.wake(mac: mac, ip: IPv4.parse(target))
                } else {
                    model.wake(mac: target, ip: model.hosts.values.first { $0.mac == target }?.ipValue
                               ?? model.favorites.values.first { $0.mac == target }?.ipValue)
                }
            case .filter(let text):
                commandFilter = text
            }
            command = ""
        } catch {
            commandError = error.localizedDescription
        }
    }

    /// 從結果推導的下一步：有 SNMP 的走訪、有 Modbus 的讀取、第一台打開
    private var suggestions: [(command: String, label: LocalizedStringKey)] {
        let all = model.sortedHosts
        var out: [(String, LocalizedStringKey)] = []
        if let h = all.first(where: { has($0, .new) }) { out.append(("open \(tail(h))", "查看新裝置 \(model.displayName(h))")) }
        if let h = all.first(where: { has($0, .snmp) }) { out.append(("snmp \(tail(h))", "走訪 \(model.displayName(h))")) }
        if let h = all.first(where: { has($0, .modbus) }) { out.append(("modbus \(tail(h))", "讀取 \(model.displayName(h))")) }
        // 新裝置剛好是第一台時不要出現兩個一樣的指令
        if let h = all.first, !out.contains(where: { $0.0 == "open \(tail(h))" }) { out.append(("open \(tail(h))", "打開 \(model.displayName(h))")) }
        return out
    }

    // MARK: 巨字答案

    @ViewBuilder private var answer: some View {
        let all = model.sortedHosts
        HStack(alignment: .bottom, spacing: 36) {
            if model.scanTask != nil {
                BigStat(value: "\(Int(model.progress * 100))%", label: LocalizedStringKey(model.status))
                BigStat(value: "\(model.observedCount)", label: "台已找到")
            } else {
                BigStat(value: "\(model.observedCount)", label: "台在線", selected: filter == .all) { filter = .all }
                BigStat(value: "\(model.openPortCount)", label: "個開放 port")
                // 沒有新裝置就不佔位置；第一次掃描只記錄，不會出現
                if !model.newKeys.isEmpty {
                    BigStat(value: "\(model.newKeys.count)", label: "台新裝置", selected: filter == .new, attention: true) {
                        filter = filter == .new ? .all : .new
                    }
                }
                let snmp = all.filter { has($0, .snmp) }.count, modbus = all.filter { has($0, .modbus) }.count
                BigStat(value: "\(snmp)", label: "台有 SNMP", selected: filter == .snmp) { filter = filter == .snmp ? .all : .snmp }
                BigStat(value: "\(modbus)", label: "台有 Modbus", selected: filter == .modbus, attention: modbus > 0) {
                    filter = filter == .modbus ? .all : .modbus
                }
            }
            Spacer(minLength: 12)
            if model.scanTask == nil {
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(suggestions, id: \.command) { s in
                        Button { execute(s.command) } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: s.command).font(Theme.mono(12, .bold))
                                Text(s.label).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .overlay(Rectangle().strokeBorder(.separator))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("執行 \(s.command)")
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: all.count)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按 ↩ 掃描 \(model.range)").font(Theme.mono(20, .bold))
            Text("指令列已經帶入你目前的網段。也可以打 open 192.168.1.10 直接連一台，或 ports 22,80 改要掃的 port。")
                .foregroundStyle(.secondary)
            Text("第一次掃描時 macOS 會詢問「區域網路」權限，請按允許。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: 列表

    @ViewBuilder private var results: some View {
        VStack(spacing: 0) {
            let hosts = shown
            DeviceList(model: model, hosts: hosts) { open(key($0)) }

            HStack {
                if !commandFilter.isEmpty {
                    Button("清除過濾「\(commandFilter)」") { commandFilter = "" }.controlSize(.small)
                }
                Text(model.status).foregroundStyle(.secondary)
                Spacer()
                Text("按兩下一列打開主機頁").foregroundStyle(.secondary)
                Button("匯出 CSV") { model.exportCSV(hosts) }.disabled(hosts.isEmpty)
            }
            .font(.callout)
            .padding(8)
        }
    }
}
// MARK: 我的最愛

struct FavoritesView: View {
    @Bindable var model: AppModel
    let search: String
    let open: (String) -> Void

    var body: some View {
        let favs = model.favorites.sorted { $0.value.ipValue < $1.value.ipValue }.filter { _, h in
            model.devices[h].matches(search, host: h)
        }
        if model.favorites.isEmpty {
            ContentUnavailableView("還沒有最愛", systemImage: "star",
                                   description: Text("在主機頁或「所有主機」的星號加入；會用 MAC 記住，DHCP 換 IP 也對得上。"))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeading(command: "scan", title: "favorites",
                                detail: String(localized: "「重掃最愛」只掃這幾台，不掃整個網段。"))
                    let online = model.favorites.keys.filter { k in model.hosts.values.contains { !model.unobservedManualIPs.contains($0.id) && ($0.favoriteKey == k || "ip:\($0.ip)" == k) } }.count
                    HStack(alignment: .bottom, spacing: 36) {
                        BigStat(value: "\(model.favorites.count)", label: "台最愛")
                        if model.hasScanned {
                            BigStat(value: "\(online)", label: "台這次在線")
                            BigStat(value: "\(model.favorites.count - online)", label: "台沒回應", attention: model.favorites.count > online)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.bottom, 6)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                        ForEach(favs, id: \.key) { key, saved in
                            card(key: key, saved: saved)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
    }

    private func card(key: String, saved: ScanHost) -> some View {
        let live = model.hosts.values.first { !model.unobservedManualIPs.contains($0.id) && ($0.favoriteKey == key || "ip:\($0.ip)" == key) }
        let h = live ?? saved
        let (badge, color): (LocalizedStringKey, Color) =
            live != nil ? ("在線", .green) : model.hasScanned ? ("這次沒回應", Theme.accent) : ("尚未掃描", .secondary)
        return Button { open(key) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(verbatim: "." + (h.ip.split(separator: ".").last.map(String.init) ?? ""))
                    .font(Theme.mono(34, .bold))
                    .frame(minWidth: 72, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.displayName(h)).font(.headline).lineLimit(1)
                        Spacer()
                        Text(badge).font(.caption.weight(.semibold))
                            .foregroundStyle(color)
                    }
                    Text("\(h.ip) · \(h.mac ?? "—")").font(Theme.mono(12)).foregroundStyle(.secondary)
                    Text(h.ports.map { "\($0.port)" }.joined(separator: " · "))
                        .font(Theme.mono(12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .contextMenu {
            Button("開啟主機頁") { open(key) }
            if let mac = h.mac {
                Button("喚醒（Wake-on-LAN）") { model.wake(mac: mac, ip: h.ipValue) }.disabled(!model.policy.canWrite)
            }
        }
    }
}

/// 讀不到 MAC 時的提示：macOS 沒給 NetScanner「區域網路」權限時，ARP 表讀出來是空的
struct LocalNetworkBanner: View {
    let rescan: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("讀不到 MAC 位址與製造商").font(.callout.bold())
                Text("NetScanner 可能沒有「區域網路」權限。請到「系統設定 › 隱私權與安全性 › 區域網路」打開 NetScanner，再重新掃描。每次重新編譯安裝新版本後，可能需要重新打開一次。")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Spacer(minLength: 8)
            Button("打開區域網路設定") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
            }
            Button("重新掃描", action: rescan)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.12)))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

/// 直接連線：輸入一台主機的 IP，不用先掃描，打開主機頁並切到要用的工具
struct ConnectHostSheet: View {
    let model: AppModel
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ip = ""
    @State private var tool = HostSession.Step.snmp

    private var valid: Bool { IPv4.parse(ip.trimmingCharacters(in: .whitespaces)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 跟「所有主機」的指令列同一個樣子：橙底標記 + 大號等寬輸入
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: tool.command)
                        .font(Theme.mono(12, .bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Theme.accent)
                        .accessibilityHidden(true)
                    TextField("IP 位址", text: $ip, prompt: Text(verbatim: "192.168.1.50"))
                        .textFieldStyle(.plain)
                        .font(Theme.mono(26, .bold))
                }
                Rectangle().fill(.primary).frame(height: 2)
            }
            Text("不用先掃描，輸入 IP 就能對這台做 SNMP Walk 或 Modbus。").font(.callout).foregroundStyle(.secondary)
            Picker("先打開", selection: $tool) {
                ForEach(HostSession.Step.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if !ip.isEmpty && !valid {
                Label("請輸入一個 IPv4 位址，例如 192.168.1.50", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Theme.accent)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("開啟") { submit() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onSubmit(submit)
    }

    private func submit() {
        guard valid, let key = try? model.openManualHost(ip) else { return }
        model.session(for: key).step = tool
        dismiss()
        open(key)
    }
}
