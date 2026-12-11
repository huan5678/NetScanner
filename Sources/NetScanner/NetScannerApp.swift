import AppKit
import Carbon
import ScannerCore
import SwiftUI

@main
struct NetScannerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        WindowGroup("NetScanner") { ContentView() }
            .commands { AppCommands() }
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // 讓 `swift run`（非 .app）也能出現在 Dock 並取得焦點
    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func applicationWillTerminate(_: Notification) { RomanInput.restore() }
}

/// 我的最愛：key 為 `ScanHost.favoriteKey`（MAC，沒有才用 IP），存最後一次看到的主機資料到 UserDefaults
enum Favorites {
    static let key = "favorites"
    static func load() -> [String: ScanHost] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ScanHost].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.favoriteKey, $0) }, uniquingKeysWith: { a, _ in a })
    }
    static func save(_ favs: [String: ScanHost]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(favs.values)), forKey: key)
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
    static func update() {
        // 等焦點真正移到新欄位（共用的 field editor）後再判斷
        DispatchQueue.main.async {
            let editor = NSApp.isActive ? NSApp.keyWindow?.firstResponder as? NSTextView : nil
            if let editor, !(editor.delegate is NSSearchField) {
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
    case all, favorites, local, routes
    case host(String)   // 主機的 favoriteKey
}

/// 整個視窗共用的狀態：網段、掃描結果、我的最愛、每台主機的步驟
@Observable @MainActor final class AppModel {
    // 記住上次用的網段與 Port；第一次開啟才帶入目前的子網路
    var range = UserDefaults.standard.string(forKey: "scanRange") ?? NetScan.localSubnet() ?? "192.168.1.1-254" {
        didSet { UserDefaults.standard.set(range, forKey: "scanRange") }
    }
    var portsText = UserDefaults.standard.string(forKey: "scanPorts") ?? "" {
        didSet { UserDefaults.standard.set(portsText, forKey: "scanPorts") }
    }
    var hosts: [UInt32: ScanHost] = [:]
    var favorites = Favorites.load() { didSet { Favorites.save(favorites) } }
    var scanTask: Task<Void, Never>?
    var progress = 0.0
    var status = String(localized: "就緒")
    var error: String?
    /// 這次掃描讀不到 ARP 表（通常是沒有「區域網路」權限），畫面上提示怎麼開權限
    var arpUnavailable = false
    var hasScanned = false
    private var sessions: [String: HostSession] = [:]

    var sortedHosts: [ScanHost] { hosts.values.sorted { $0.ipValue < $1.ipValue } }
    var openPortCount: Int { hosts.values.reduce(0) { $0 + $1.ports.count } }

    /// 手動輸入的主機（沒掃描過也能直接做 SNMP、Modbus）；重新掃描網段時保留
    private(set) var manualIPs: Set<UInt32> = []

    /// 直接連到一台主機：加進主機清單，回傳打開主機頁用的 key
    func openManualHost(_ text: String) throws -> String {
        guard let ip = IPv4.parse(text.trimmingCharacters(in: .whitespaces)) else {
            throw ScanError.badRange(text)
        }
        manualIPs.insert(ip)
        if hosts[ip] == nil { hosts[ip] = ScanHost(ipValue: ip) }
        return hosts[ip]!.favoriteKey
    }

    /// 先找這次掃描的結果（MAC 或 IP 對上都算），找不到才用最愛裡存的上次資料
    func host(for key: String) -> ScanHost? {
        hosts.values.first { $0.favoriteKey == key || "ip:\($0.ip)" == key } ?? favorites[key]
    }

    /// 切換主機時保留每台的步驟結果
    func session(for key: String) -> HostSession {
        if let s = sessions[key] { return s }
        let s = HostSession()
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

    // MARK: 掃描整個網段

    func startScan() {
        do { try scan(ips: NetScan.parseRange(range)) } catch { self.error = error.localizedDescription }
    }

    func rescanFavorites() {
        let ips = Set(favorites.values.map(\.ipValue)).sorted()
        guard !ips.isEmpty else { error = String(localized: "我的最愛是空的"); return }
        do { try scan(ips: ips) } catch { self.error = error.localizedDescription }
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

    private func scan(ips: [UInt32]) throws {
        guard scanTask == nil else { return }
        let ports = try NetScan.parsePorts(portsText)
        error = nil
        arpUnavailable = false
        hosts = Dictionary(uniqueKeysWithValues: manualIPs.map { ($0, hosts[$0] ?? ScanHost(ipValue: $0)) })
        progress = 0
        hasScanned = true
        scanTask = Task {
            for await event in NetScan.scan(ips: ips, ports: ports) {
                switch event {
                case .host(let h): hosts[h.ipValue] = h; updateFavorite(h)
                case .progress(let p, let s): progress = p; status = s
                case .arpUnavailable: arpUnavailable = true
                }
            }
            if Task.isCancelled { status = String(localized: "已停止") }
            scanTask = nil
        }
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
            if case .host(let n) = event { found = n; hosts[n.ipValue] = n; updateFavorite(n) }
        }
        if Task.isCancelled { s.portState = .failed(String(localized: "已停止")); return }
        s.portState = found.map { .done(String(localized: "\($0.ports.count) 個開放 · \(elapsed(since: start))")) }
            ?? .failed(String(localized: "主機沒有回應"))
    }

    /// 執行主機頁目前選的工具；三個工具互相獨立
    func run(key: String) {
        let s = session(for: key)
        guard let ip = host(for: key)?.ip else { return }
        s.perform { [self] in
            switch s.step {
            case .ports: await rescan(key: key, session: s)
            case .snmp: await s.snmp.run(ip: ip, account: key)
            case .modbus: await s.modbus.read(ip: ip)
            }
        }
    }
}

func elapsed(since start: Date) -> String {
    String(format: "%.1f s", Date().timeIntervalSince(start))
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var selection: SidebarItem? = .all
    @State private var search = ""
    @State private var showInspector = true
    @State private var inspectorShown = true
    @State private var connecting = false
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var localRefresh = 0
    @State private var local = LocalModel()
    @State private var routes = RoutesModel()
    @FocusState private var focus: InputField?

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model, selection: $selection, search: search)
                .navigationSplitViewColumnWidth(min: 250, ideal: 250, max: 340)   // 最小＝預設寬：開設定欄時不會從左側邊欄借寬度（借了會先縮再彈回）
        } detail: {
            detail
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
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .frame(minWidth: 1000, minHeight: 600)
        .focusedSceneValue(\.scanCommands, commands)
        .sheet(isPresented: $connecting) {
            ConnectHostSheet(model: model) { key in selection = .host(key) }
        }
        #if QA
        .onChange(of: columns) { QARunner.sidebarChanges += 1 }
        .task { await QARunner.runIfRequested(model: model, selection: $selection, showInspector: $showInspector, connecting: $connecting) }
        #endif
        .onChange(of: focus) { RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in RomanInput.update() }
    }

    @ViewBuilder private var detail: some View {
        switch selection ?? .all {
        case .all: AllHostsView(model: model, search: search, focus: $focus, connect: { connecting = true }) { selection = .host($0) }
        case .favorites: FavoritesView(model: model, search: search) { selection = .host($0) }
        case .local: LocalConnectionsView(model: local, search: search, refreshToken: localRefresh)
        case .routes: RoutesView(model: routes, search: search, refreshToken: localRefresh)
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
            scanning: model.scanTask != nil,
            hostBusy: session?.busy ?? false,
            hasHosts: !model.hosts.isEmpty,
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
            connect: { connecting = true })
    }

    /// 工具列的主要動作：我的最愛是「重掃最愛」；掃描網段在「所有主機」頁上方，主機頁的執行鈕在工具切換旁
    @ToolbarContentBuilder private var mainAction: some ToolbarContent {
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
            case .favorites:
                Button { model.scanTask == nil ? model.rescanFavorites() : model.stopScan() } label: {
                    Label(model.scanTask == nil ? LocalizedStringKey("重掃最愛") : "停止",
                          systemImage: model.scanTask == nil ? "arrow.clockwise" : "stop.fill")
                        .labelStyle(.titleAndIcon)
                        .contentTransition(.symbolEffect(.replace))
                }
                .animation(.easeOut(duration: 0.2), value: model.scanTask == nil)
                .help("只掃我的最愛裡的主機（⇧⌘R）")
            default:
                EmptyView()
            }
        }
    }

    private var searchPrompt: LocalizedStringKey {
        switch selection ?? .all {
        case .local: "過濾程式、位址、port"
        case .routes: "過濾路由表"
        case .host: "過濾這台的結果"
        default: "過濾名稱、IP、廠商、服務"
        }
    }

    private var title: String {
        switch selection ?? .all {
        case .all: String(localized: "所有主機")
        case .favorites: String(localized: "我的最愛")
        case .local: String(localized: "本機連線")
        case .routes: String(localized: "本機路由")
        case .host(let key): model.host(for: key).map { $0.name ?? $0.ip } ?? "NetScanner"
        }
    }

    private var subtitle: String {
        switch selection ?? .all {
        case .all:
            model.hosts.isEmpty ? (model.scanTask == nil ? String(localized: "尚未掃描") : model.status)
                : String(localized: "\(model.hosts.count) 台 · \(model.openPortCount) 個開放 port")
        case .favorites: String(localized: "\(model.favorites.count) 台 · 依 MAC 記住")
        case .local, .routes: ""
        case .host(let key): model.host(for: key)?.ip ?? ""
        }
    }
}

// MARK: 側邊欄

struct SidebarView: View {
    @Bindable var model: AppModel
    @Binding var selection: SidebarItem?
    let search: String

    private func matches(_ h: ScanHost) -> Bool {
        let q = search.lowercased()
        return q.isEmpty || [h.name ?? "", h.ip, h.vendor ?? "", h.mac ?? ""].joined(separator: " ").lowercased().contains(q)
    }

    var body: some View {
            List(selection: $selection) {
                Section("總覽") {
                    Label("所有主機", systemImage: "network")
                        .badge(model.hosts.count)
                        .tag(SidebarItem.all)
                    Label("我的最愛", systemImage: "star")
                        .tag(SidebarItem.favorites)
                    Label("本機連線", systemImage: "laptopcomputer")
                        .tag(SidebarItem.local)
                    Label("本機路由", systemImage: "arrow.triangle.branch")
                        .tag(SidebarItem.routes)
                }
                let favs = model.favorites.sorted { $0.value.ipValue < $1.value.ipValue }.filter { matches($0.value) }
                if !favs.isEmpty {
                    Section("我的最愛") {
                        ForEach(favs, id: \.key) { key, saved in
                            let h = model.host(for: key) ?? saved
                            HostRow(host: h, starred: true).tag(SidebarItem.host(key))
                        }
                    }
                }
                // 已在「我的最愛」的主機不重複列出
                let list = model.sortedHosts.filter { matches($0) && model.favoriteKey(for: $0) == nil }
                if !list.isEmpty {
                    Section("主機 · \(list.count)") {
                        ForEach(list) { h in
                            HostRow(host: h, starred: false).tag(SidebarItem.host(h.favoriteKey))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
    }
}

/// 「所有主機」頁最上方：網段、Port、掃描
struct ScanBar: View {
    @Bindable var model: AppModel
    var focus: FocusState<InputField?>.Binding
    let connect: () -> Void
    /// 停止打字一下子才檢查，不會打一個字就跳錯
    @State private var checked = (range: "", ports: "")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                // 可貼上多行；以逗號、空白或換行分隔
                TextField("網段", text: $model.range,
                          prompt: Text("網段，例如 192.168.0.1-254、192.168.0.0/24（可用逗號、空白、換行分隔）"), axis: .vertical)
                    .lineLimit(1...4)
                    .focused(focus, equals: .range)
                    .help("單一 IP、範圍（192.168.0.1-254 或 192.168.0.200-192.168.1.20）或 CIDR（192.168.0.0/24）；多段用逗號、空白或換行分隔")
                TextField(text: $model.portsText, prompt: Text("Port（留白 = 常用 port），例如 1-1024,3389")) { Text(verbatim: "Port") }
                    .focused(focus, equals: .ports)
                    .frame(width: 280)
                    .help("單一 port 或範圍，例如 22,80,1-1024；留白 = 常用 port")
                Button { model.scanTask == nil ? model.startScan() : model.stopScan() } label: {
                    Label(model.scanTask == nil ? LocalizedStringKey("掃描") : "停止",
                          systemImage: model.scanTask == nil ? "play.fill" : "stop.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderedProminent)
                .animation(.easeOut(duration: 0.2), value: model.scanTask == nil)
                .help("掃描這個網段（⌘R）")
                Button("直接連線…", action: connect)
                    .help("不用掃描，輸入一台主機的 IP 直接做 SNMP Walk 或 Modbus（⌘K）")
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onSubmit(model.startScan)
            preview
                .task(id: "\(model.range)\u{0}\(model.portsText)") {
                    if checked.range.isEmpty && checked.ports.isEmpty {
                        checked = (model.range, model.portsText)   // 開啟時馬上顯示
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled { checked = (model.range, model.portsText) }
                }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .padding(10)
        .animation(.easeOut(duration: 0.15), value: model.error)
    }

    /// 邊打邊檢查：顯示要掃幾個位址、幾個 port，打錯當場標紅，範圍太大先提醒
    @ViewBuilder private var preview: some View {
        let ips = Result { try NetScan.parseRange(checked.range) }
        let ports = Result { try NetScan.parsePorts(checked.ports) }
        switch (ips, ports) {
        case (.failure(let e), _), (_, .failure(let e)):
            Label(e.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        case (.success(let i), .success(let p)):
            if i.count > 1024 {
                Label("共 \(i.count) 個位址、\(p.count) 個 port，範圍很大，掃描可能要好幾分鐘", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text("共 \(i.count) 個位址、\(p.count) 個 port").font(.caption).foregroundStyle(.secondary)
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
                        .font(.caption).foregroundStyle(.orange)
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

struct HostRow: View {
    let host: ScanHost
    let starred: Bool
    var body: some View {
        HStack {
            Label(host.name ?? host.ip, systemImage: starred ? "star.fill" : "desktopcomputer")
                .lineLimit(1)
            Spacer()
            Text(verbatim: "." + (host.ip.split(separator: ".").last.map(String.init) ?? ""))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

// MARK: 所有主機

struct AllHostsView: View {
    enum Filter: Hashable { case all, snmp, modbus }

    @Bindable var model: AppModel
    let search: String
    var focus: FocusState<InputField?>.Binding
    let connect: () -> Void
    let open: (String) -> Void
    @State private var filter = Filter.all
    @State private var selection: ScanHost.ID?

    private func has(_ h: ScanHost, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .snmp: h.ports.contains { $0.port == 161 && $0.transport == .udp }
        case .modbus: h.ports.contains { $0.port == 502 && $0.transport == .tcp }
        }
    }

    private var shown: [ScanHost] {
        let q = search.lowercased()
        return model.sortedHosts.filter { h in
            guard has(h, filter) else { return false }
            guard !q.isEmpty else { return true }
            let hay = [h.name ?? "", h.ip, h.vendor ?? "", h.mac ?? ""] + h.ports.map { "\($0.port) \($0.service) \($0.banner ?? "")" }
            return hay.joined(separator: " ").lowercased().contains(q)
        }
    }

    private func key(_ h: ScanHost) -> String { model.favoriteKey(for: h) ?? h.favoriteKey }

    var body: some View {
        VStack(spacing: 0) {
            ScanBar(model: model, focus: focus, connect: connect)
            if model.arpUnavailable { LocalNetworkBanner(rescan: model.startScan) }
            Divider()
            if model.hosts.isEmpty && model.scanTask == nil {
                ContentUnavailableView {
                    Label("從掃描網段開始", systemImage: "dot.radiowaves.left.and.right")
                } description: {
                    Text("上方已經帶入你目前的網段。按「掃描」或 ⌘R，找到的主機會出現在左邊；點一台就能往下做 SNMP、Modbus。")
                } actions: {
                    Text("第一次掃描時 macOS 會詢問「區域網路」權限，請按允許。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                results
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var results: some View {
            VStack(spacing: 0) {
                let all = model.sortedHosts
                let snmpCount = all.filter { has($0, .snmp) }.count, modbusCount = all.filter { has($0, .modbus) }.count
                Picker("只顯示", selection: $filter) {
                    Text("全部 \(all.count)").tag(Filter.all)
                    Text("有 SNMP \(snmpCount)").tag(Filter.snmp)
                    Text("有 Modbus \(modbusCount)").tag(Filter.modbus)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)

                Table(shown, selection: $selection) {
                    TableColumn("") { h in
                        let starred = model.favoriteKey(for: h) != nil
                        Button { model.toggleFavorite(h) } label: {
                            Image(systemName: starred ? "star.fill" : "star")
                                .foregroundStyle(starred ? Color.yellow : Color.secondary)
                                .contentTransition(.symbolEffect(.replace))
                                .animation(.easeOut(duration: 0.2), value: starred)
                        }
                        .buttonStyle(.plain)
                        .help(starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                        .accessibilityLabel(starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                    }
                    .width(22)
                    TableColumn("名稱") { h in Text(h.name ?? "—").textSelection(.enabled) }
                        .width(min: 100, ideal: 140)
                    TableColumn("IP") { h in Text(h.ip).monospacedDigit().textSelection(.enabled) }
                        .width(min: 110, ideal: 120)
                    TableColumn("製造商") { h in Text(h.vendor ?? "") }
                        .width(min: 100, ideal: 130)
                    TableColumn("服務") { h in
                        Text(h.ports.map { $0.service.isEmpty ? "\($0.port)" : $0.service }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 100, ideal: 150)
                    TableColumn("MAC 位址") { h in Text(h.mac ?? "").font(.body.monospaced()).textSelection(.enabled) }
                        .width(min: 130, ideal: 140)
                }
                .contextMenu(forSelectionType: ScanHost.ID.self) { ids in
                    if let h = ids.first.flatMap({ model.hosts[$0] }) {
                        Button("開啟主機頁") { open(key(h)) }
                        Button(model.favoriteKey(for: h) == nil ? LocalizedStringKey("加入我的最愛") : "從我的最愛移除") {
                            model.toggleFavorite(h)
                        }
                    }
                } primaryAction: { ids in
                    // 按兩下開主機頁
                    if let h = ids.first.flatMap({ model.hosts[$0] }) { open(key(h)) }
                }

                HStack {
                    Text(model.status).foregroundStyle(.secondary)
                    Spacer()
                    Text("按兩下一列打開主機頁").foregroundStyle(.secondary)
                    Button("匯出 CSV") { model.exportCSV(shown) }.disabled(shown.isEmpty)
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
        let q = search.lowercased()
        let favs = model.favorites.sorted { $0.value.ipValue < $1.value.ipValue }.filter { _, h in
            q.isEmpty || [h.name ?? "", h.ip, h.vendor ?? "", h.mac ?? ""].joined(separator: " ").lowercased().contains(q)
        }
        if model.favorites.isEmpty {
            ContentUnavailableView("還沒有最愛", systemImage: "star",
                                   description: Text("在主機頁或「所有主機」的星號加入；會用 MAC 記住，DHCP 換 IP 也對得上。"))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("「重掃最愛」只掃這幾台，不掃整個網段。")
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                        ForEach(favs, id: \.key) { key, saved in
                            card(key: key, saved: saved)
                        }
                    }
                }
                .padding(24)
            }
        }
    }

    private func card(key: String, saved: ScanHost) -> some View {
        let live = model.hosts.values.first { $0.favoriteKey == key || "ip:\($0.ip)" == key }
        let h = live ?? saved
        let (badge, color): (LocalizedStringKey, Color) =
            live != nil ? ("在線", .green) : model.hasScanned ? ("這次沒回應", .secondary) : ("尚未掃描", .secondary)
        return Button { open(key) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                    Text(h.name ?? h.ip).font(.headline)
                    Spacer()
                    Text(badge).font(.caption).padding(.horizontal, 8).padding(.vertical, 2)
                        .background(color.opacity(0.15), in: Capsule())
                        .foregroundStyle(color)
                }
                Text("\(h.ip) · \(h.mac ?? "—")").font(.callout.monospaced()).foregroundStyle(.secondary)
                Text(h.ports.map { "\($0.port)/\($0.transport.rawValue)" }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
    }
}

/// 讀不到 MAC 時的提示：macOS 沒給 NetScanner「區域網路」權限時，ARP 表讀出來是空的
struct LocalNetworkBanner: View {
    let rescan: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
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
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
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
            Text("直接連線到主機").font(.headline)
            Text("不用先掃描，輸入 IP 就能對這台做 SNMP Walk 或 Modbus。").font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("IP 位址", text: $ip, prompt: Text(verbatim: "192.168.1.50"))
                Picker("先打開", selection: $tool) {
                    ForEach(HostSession.Step.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if !ip.isEmpty && !valid {
                Text("請輸入一個 IPv4 位址，例如 192.168.1.50").font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("開啟") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onSubmit(submit)
    }

    private func submit() {
        guard valid, let key = try? model.openManualHost(ip) else { return }
        model.session(for: key).step = tool
        dismiss()
        open(key)
    }
}
