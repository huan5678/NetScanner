import Network
import ScannerCore
import SwiftUI
import UserNotifications

/// 本機路由：服務順序（誰負責對外）、各服務的 IPv4 設定與永久靜態路由（哪些網段走哪個 gateway）
@Observable @MainActor final class RoutesModel {
    struct Row: Identifiable { let id = UUID(); var destination = "", mask = "255.255.255.0", gateway = "" }

    var services: [NetworkService] = []
    private var loadedOrder: [String] = []
    var service: String?                       // 正在編輯的服務
    var config = ServiceConfig(manual: false)
    private var loadedConfig = ServiceConfig(manual: false)
    var rows: [Row] = []
    private var loadedRoutes: [StaticRoute] = []
    var table: [RouteEntry] = []
    var loading = false
    var pending: (title: String, commands: [[String]])?   // 等使用者確認的指令
    var error: String?
    /// 設定檔區的提示（例如「已經是這組設定」）
    var notice: String?

    // MARK: 設定檔
    var profiles: [RouteProfile] = {
        guard let d = UserDefaults.standard.data(forKey: "routeProfiles") else { return [] }
        return (try? JSONDecoder().decode([RouteProfile].self, from: d)) ?? []
    }() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: "routeProfiles") }
    }
    var profile: String?   // 選取的設定檔名稱

    // MARK: 自動套用
    enum Match: Equatable { case same(String), different(String), multiple([String]) }
    /// 目前網路符合哪一組設定檔，以及這台是不是已經是那組設定
    private(set) var match: Match?
    var autoNotify = UserDefaults.standard.object(forKey: "routeAutoNotify") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoNotify, forKey: "routeAutoNotify") }
    }
    @ObservationIgnored var watcher: AnyObject?    // 網路變化監看（NWPathMonitor）
    @ObservationIgnored private var notified = ""   // 已經提醒過的「網路＋設定檔」，換網路才會再提醒

    var network: NetworkState? { Routes.state(table: table, services: services) }

    func setTrigger(_ t: RouteTrigger?, for name: String) {
        guard let i = profiles.firstIndex(where: { $0.name == name }) else { return }
        profiles[i].trigger = t
        Task { await refreshMatch() }
    }

    /// 比對目前網路；符合時再看設定是否已經相同（相同就不必提醒）
    func refreshMatch() async {
        guard let n = network else { match = nil; return }
        let snapshot = profiles
        let matches = profiles.filter { $0.trigger.map { Routes.matches($0, n) } ?? false }
        guard let p = matches.first else { match = nil; return }
        guard matches.count == 1 else { match = .multiple(matches.map(\.name)); return }
        let now = await current()
        guard !Task.isCancelled, n == network, snapshot == profiles else { return }
        let plan = try? Routes.plan(p, services: services, configs: now.configs, routes: now.routes)
        match = (plan?.commands.isEmpty ?? false) ? .same(p.name) : .different(p.name)
    }

    /// 網路變了（插拔網卡、換 Wi‑Fi、gateway 改變）：重新讀取並比對，符合又不同時提醒一次
    func networkChanged() async {
        let site = SiteCatalog.shared.currentID
        if orderChanged || serviceChanged {
            // 本機路由頁有還沒套用的修改：不重新讀取（會蓋掉正在編輯的內容），只更新路由表再比對
            table = await Routes.table()
            await refreshMatch()
        } else {
            await reload()
        }
        guard site == SiteCatalog.shared.currentID else { return }
        Monitoring.shared.quality.routeChanged(network?.key.replacingOccurrences(of: "|", with: " · ") ?? "—")
        guard autoNotify, let n = network, case .different(let name) = match else { return }
        let key = n.key + "|" + name
        guard key != notified else { return }
        notified = key
        // App 在前景時本機路由頁已經有提示，不另外跳通知
        if !NSApp.isActive { RouteNotifier.shared.post(profile: name, service: n.service ?? n.device, gateway: n.gateway) }
    }

    func confirm(profileNamed name: String) async {
        profile = name
        await confirmProfile()
    }

    /// 讀這台每個服務目前的 IP 設定與靜態路由
    private func current() async -> (configs: [String: ServiceConfig], routes: [String: [StaticRoute]]) {
        var c: [String: ServiceConfig] = [:], r: [String: [StaticRoute]] = [:]
        for s in services {
            c[s.name] = await Routes.config(of: s.name)
            r[s.name] = await Routes.staticRoutes(of: s.name)
        }
        return (c, r)
    }

    /// 把這台目前的設定存成設定檔；同名就覆蓋
    func saveProfile(named raw: String) async {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        await reload()
        let now = await current()
        // 覆蓋同名設定檔時保留它的自動套用條件
        let p = RouteProfile(name: name, order: services.map(\.name), configs: now.configs, routes: now.routes,
                             trigger: profiles.first { $0.name == name }?.trigger)
        if let i = profiles.firstIndex(where: { $0.name == name }) { profiles[i] = p } else { profiles.append(p) }
        profile = name
        notice = String(localized: "已把目前的設定存成「\(name)」")
    }

    func deleteProfile() {
        if let profile { SiteCatalog.shared.unlink(profile) }
        profiles.removeAll { $0.name == profile }
        profile = profiles.first?.name
        notice = nil
    }

    /// 跟目前的設定比較，只列出要改的指令；IP 打錯會在這裡就擋下
    func confirmProfile() async {
        guard let p = profiles.first(where: { $0.name == profile }) else { return }
        notice = nil
        await reload()
        let now = await current()
        do {
            let plan = try Routes.plan(p, services: services, configs: now.configs, routes: now.routes)
            if plan.commands.isEmpty {
                notice = String(localized: "這台 Mac 已經是「\(p.name)」的設定")
                return
            }
            let skip = plan.skipped.isEmpty ? "" : String(localized: "（略過這台沒有的服務：\(plan.skipped.joined(separator: "、"))）")
            pending = (String(localized: "套用設定檔「\(p.name)」") + skip, plan.commands)
        } catch {
            self.error = error.localizedDescription
        }
    }

    var orderChanged: Bool { services.map(\.name) != loadedOrder }
    var routes: [StaticRoute] { rows.map { StaticRoute(destination: $0.destination, mask: $0.mask, gateway: $0.gateway) } }
    var serviceChanged: Bool { config != loadedConfig || routes != loadedRoutes }

    func reload() async {
        loading = true
        services = await Routes.services()
        loadedOrder = services.map(\.name)
        if service == nil || !loadedOrder.contains(service!) {
            service = services.first { $0.enabled && $0.device != nil }?.name ?? services.first?.name
        }
        await loadService()
        table = await Routes.table()
        loading = false
        await refreshMatch()
    }

    func loadService() async {
        guard let s = service else { return }
        loadedConfig = await Routes.config(of: s)
        config = loadedConfig
        loadedRoutes = await Routes.staticRoutes(of: s)
        rows = loadedRoutes.map { Row(destination: $0.destination, mask: $0.mask, gateway: $0.gateway) }
    }

    func move(_ i: Int, by d: Int) {
        guard services.indices.contains(i + d) else { return }
        services.swapAt(i, i + d)
    }

    func addRow() { rows.append(Row(gateway: config.router)) }

    func confirmOrder() {
        pending = (String(localized: "套用服務順序"), [Routes.orderCommand(services)])
    }

    /// 先驗證再跳確認：IP 打錯時直接顯示錯誤，不會要密碼
    func confirmService() {
        guard let s = service else { return }
        do {
            var cmds: [[String]] = []
            if config != loadedConfig { cmds.append(try Routes.configCommand(service: s, config)) }
            cmds.append(try Routes.routesCommand(service: s, routes))
            pending = (String(localized: "套用「\(s)」的設定"), cmds)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func apply(_ cmds: [[String]]) async {
        do {
            try await Routes.execute(cmds)
        } catch RouteError.cancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
        try? await Task.sleep(for: .seconds(1))   // 等系統套用完新設定再讀回
        await reload()
    }
}

struct RoutesView: View {
    @Bindable var model: RoutesModel
    let search: String
    let refreshToken: Int

    private var shownTable: [RouteEntry] {
        let q = search.lowercased()
        guard !q.isEmpty else { return model.table }
        return model.table.filter { "\($0.destination) \($0.gateway) \($0.flags) \($0.netif)".lowercased().contains(q) }
    }

    /// 路由表裡第一條 default 走的介面：目前真正負責對外的那張網卡
    private var defaultInterface: String? { model.table.first { $0.destination == "default" }?.netif }

    var body: some View {
        // 標題與各區塊在同一個捲動欄、同樣的左右邊距，寬度對齊
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    PageHeading(command: "route", title: defaultInterface.map { "default → \($0)" } ?? "default → —",
                                detail: "\(model.services.filter(\.enabled).count) services · \(model.table.count) routes")
                    HStack(alignment: .bottom, spacing: 36) {
                        BigStat(value: defaultInterface ?? "—", label: "預設對外介面")
                        BigStat(value: "\(model.services.filter(\.enabled).count)", label: "個網路服務")
                        BigStat(value: "\(model.rows.count)", label: "條靜態路由")
                        BigStat(value: "\(model.table.count)", label: "條生效路由")
                        Spacer(minLength: 0)
                    }
                }
                profileSection
                orderSection
                serviceSection
                tableSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .disabled(model.loading)
        .task { await model.reload() }
        .onChange(of: refreshToken) { Task { await model.reload() } }
        .onChange(of: model.service) { Task { await model.loadService() } }
        .alert(model.pending.map { Text($0.title) } ?? Text(verbatim: ""),
               isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
               presenting: model.pending) { p in
            Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("輸入密碼並套用") { Task { await model.apply(p.commands) } }
        } message: { p in
            Text("會以管理員權限執行：\n\n\(p.commands.map { $0.dropFirst().joined(separator: " ") }.joined(separator: "\n"))\n\n設錯可能讓網路暫時斷線；清空靜態路由再套用即可還原。")
        }
        .alert("無法套用", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") {}
        } message: {
            Text(model.error ?? "")
        }
    }

    private func networkBanner(_ n: NetworkState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(n.service ?? n.device)（\(n.device)）· gateway \(n.gateway ?? "—")").font(Theme.mono(12))
                switch model.match {
                case .different(let name): Text("符合「\(name)」，但目前的設定跟它不同。").font(.callout.weight(.semibold))
                case .same(let name): Text("符合「\(name)」，設定相同。").font(.callout).foregroundStyle(.secondary)
                case .multiple(let names): Text("符合多組設定檔，請自行選擇。").help(names.joined(separator: " · "))
                case nil: Text("沒有符合條件的設定檔。").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if case .different(let name) = model.match {
                Button("套用「\(name)」…") { Task { await model.confirm(profileNamed: name) } }
                    .buttonStyle(AccentButtonStyle())
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private var profileList: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text("設定檔"); Text("網路服務"); Text("預設 gateway 在"); Text("現在")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(model.profiles) { p in
                let state: (LocalizedStringKey, Bool) = switch model.match {
                case .different(p.name): ("符合 · 設定不同", true)
                case .same(p.name): ("符合 · 設定相同", false)
                case .multiple(let names) where names.contains(p.name): ("符合", false)
                default: ("—", false)
                }
                GridRow {
                    Button { model.profile = p.name } label: {
                        Text(p.name).fontWeight(model.profile == p.name ? .bold : .regular)
                            .underline(model.profile == p.name)
                    }
                    .buttonStyle(.plain)
                    Text(p.trigger.map { $0.service ?? String(localized: "任何服務") } ?? "—")
                    Text(verbatim: p.trigger.map { $0.subnet.isEmpty ? "—" : $0.subnet } ?? "—").font(Theme.mono(12))
                    Text(state.0).font(.caption.weight(state.1 ? .bold : .regular))
                        .foregroundStyle(state.1 ? Theme.accent : .secondary)
                }
            }
        }
    }

    @State private var naming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    private var profileSection: some View {
        Panel(title: "設定檔", footer: "把服務順序、各服務的 IP 設定和靜態路由存成一組，例如「公司」「家裡」，之後一鍵切換。套用前會列出要執行的指令。") {
            if let n = model.network { networkBanner(n) }
            if model.profiles.isEmpty {
                Text("還沒有設定檔。先把下面的順序與服務設定調好，再按「存成設定檔…」。").foregroundStyle(.secondary)
                HStack { Spacer(); Button("存成設定檔…") { newName = ""; naming = true } }
            } else {
                profileList
                Divider()
                if let name = model.profile, let p = model.profiles.first(where: { $0.name == name }) {
                    HStack {
                        Text("「\(name)」的自動套用條件").font(.callout.weight(.semibold))
                        Spacer()
                        Button("刪除") { confirmDelete = true }
                        Button("存成設定檔…") { newName = name; naming = true }
                        Button("套用…") { Task { await model.confirmProfile() } }
                    }
                    .controlSize(.small)
                    TriggerEditor(model: model, profile: p).id(name)
                }
            }
            Toggle("偵測到符合的網路時通知我", isOn: $model.autoNotify)
                .onChange(of: model.autoNotify) { if model.autoNotify { RouteNotifier.shared.requestAuthorization() } }
            Text("只會提醒，不會自己改設定。按通知裡的「套用…」後，一樣先列出要執行的指令，再輸入管理員密碼。同一個網路只提醒一次，換網路後才會再提醒。")
                .font(.caption).foregroundStyle(.secondary)
            if let n = model.notice { Text(n).font(.callout).foregroundStyle(.secondary) }
        }
        .onAppear { if model.profile == nil { model.profile = model.profiles.first?.name } }
        .alert("存成設定檔", isPresented: $naming) {
            TextField("名稱", text: $newName, prompt: Text("例如 公司"))
            Button("取消", role: .cancel) {}
            Button("儲存") { Task { await model.saveProfile(named: newName) } }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            Text("會存下這台 Mac 目前已生效的設定（還沒套用的修改不會存）。同名會覆蓋。")
        }
        .confirmationDialog("刪除設定檔「\(model.profile ?? "")」？", isPresented: $confirmDelete) {
            Button("刪除", role: .destructive) { model.deleteProfile() }
        } message: {
            Text("只會刪除這組設定檔，不會改動目前的網路設定。")
        }
    }

    private var orderSection: some View {
        Panel(title: "服務順序", footer: "連上的服務中，排最前面且有 Router 的負責預設對外。例如讓 Wi-Fi 對外，就把 Wi-Fi 排在有線網路前面。") {
            ForEach(Array(model.services.enumerated()), id: \.element.id) { i, s in
                HStack {
                    Text(verbatim: "\(i + 1)").font(Theme.mono(15, .bold)).frame(minWidth: 18, alignment: .trailing)
                    Text(s.name)
                    if let d = s.device { Text(d).font(Theme.mono(12)).foregroundStyle(.secondary) }
                    if !s.enabled { Text("停用").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Button { model.move(i, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0).help("往前移")
                    Button { model.move(i, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(i == model.services.count - 1).help("往後移")
                }
                .buttonStyle(.borderless)
            }
            HStack {
                Spacer()
                Button("還原") { Task { await model.reload() } }.disabled(!model.orderChanged)
                Button("套用順序…") { model.confirmOrder() }.buttonStyle(AccentButtonStyle()).disabled(!model.orderChanged)
            }
        }
    }

    private var serviceSection: some View {
        Panel(title: "服務設定", footer: "靜態路由會一直保存，這個服務連上時自動生效。例如內部網段 10.0.0.0／255.0.0.0 走有線網路的 Gateway。") {
            Picker("服務", selection: $model.service) {
                ForEach(model.services) { Text($0.name).tag(Optional($0.name)) }
            }
            .fixedSize()
            Picker("IPv4", selection: $model.config.manual) {
                Text("DHCP").tag(false)
                Text("手動").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if model.config.manual {
                Group {
                    TextField("IP 位址", text: $model.config.ip, prompt: Text(verbatim: "10.10.1.50")).formRow("IP 位址")
                    TextField("子網路遮罩", text: $model.config.mask, prompt: Text(verbatim: "255.255.255.0")).formRow("子網路遮罩")
                    TextField("Router", text: $model.config.router, prompt: Text(verbatim: "10.10.1.1")).formRow("Router")
                }
                .textFieldStyle(.roundedBorder)
                .font(Theme.mono(13))
                .frame(maxWidth: 360)
            } else {
                // 不在系統表單裡，LabeledContent 不會把值推到右邊，所以自己排
                HStack { Text("IP 位址"); Spacer(); Text(model.config.ip.isEmpty ? "—" : model.config.ip).font(Theme.mono(13)).textSelection(.enabled) }
                HStack { Text("Router"); Spacer(); Text(model.config.router.isEmpty ? "—" : model.config.router).font(Theme.mono(13)).textSelection(.enabled) }
            }
            Divider()

            LabeledContent("靜態路由") {
                Button("新增路由") { model.addRow() }
            }
            ForEach($model.rows) { $r in
                HStack {
                    TextField("目的網段", text: $r.destination, prompt: Text(verbatim: "10.0.0.0"))
                        .textFieldStyle(.roundedBorder)
                    TextField("子網路遮罩", text: $r.mask, prompt: Text(verbatim: "255.0.0.0"))
                        .textFieldStyle(.roundedBorder)
                    TextField("Gateway", text: $r.gateway, prompt: Text(verbatim: "10.10.1.1"))
                        .textFieldStyle(.roundedBorder)
                    Button { model.rows.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("移除這條路由")
                }
                .labelsHidden()
                .font(Theme.mono(13))
            }
            HStack {
                Spacer()
                Button("還原") { Task { await model.loadService() } }.disabled(!model.serviceChanged)
                Button("套用…") { model.confirmService() }.buttonStyle(AccentButtonStyle()).disabled(!model.serviceChanged)
            }
        }
    }

    private var tableSection: some View {
        Panel(title: "目前的路由表", footer: "VPN 連線時可能覆蓋這些路由。") {
            if model.loading { ProgressView().controlSize(.small) }
            Button("重新整理") { Task { await model.reload() } }.help("重新讀取（⌘R）")
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("目的地"); Text("Gateway"); Text("Flags"); Text("介面")
                }
                .foregroundStyle(.secondary)
                ForEach(shownTable) { r in
                    GridRow {
                        Text(r.destination).bold(); Text(r.gateway).foregroundStyle(.secondary); Text(r.flags).foregroundStyle(.secondary); Text(r.netif)
                    }
                    .font(Theme.mono(13))
                    .textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: 自動套用條件

/// 選取那組設定檔的條件：網路服務與預設 gateway 所在網段
struct TriggerEditor: View {
    @Bindable var model: RoutesModel
    let profile: RouteProfile
    @State private var subnet = ""
    @State private var error: String?

    private var service: Binding<String?> {
        Binding(get: { profile.trigger?.service },
                set: { save(service: $0, subnet: profile.trigger?.subnet ?? "") })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Picker("網路服務", selection: service) {
                    Text("任何服務").tag(String?.none)
                    ForEach(model.services) { Text($0.name).tag(Optional($0.name)) }
                }
                .frame(minWidth: 230, maxWidth: 320)
                Text("預設 gateway 在網段")
                TextField("預設 gateway 在網段", text: $subnet, prompt: Text("留白＝只看網路服務"))
                    .labelsHidden()
                    .font(.body.monospaced())
                    .frame(maxWidth: 240)
                    .onSubmit { commitSubnet() }
                Button("用目前的網路") { useCurrent() }.disabled(model.network == nil)
            }
            if let error { Text(error).font(.callout).foregroundStyle(Theme.accent) }
            Text("兩個條件都符合才算。網路服務選「任何服務」就只看 gateway 網段。按 Return 儲存網段。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { subnet = profile.trigger?.subnet ?? "" }
        .onDisappear { commitSubnet() }
    }

    private func commitSubnet() {
        save(service: profile.trigger?.service, subnet: subnet)
    }

    private func save(service: String?, subnet raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            do { _ = try Routes.cidr(text) } catch { self.error = error.localizedDescription; return }
        }
        error = nil
        let t = RouteTrigger(service: service, subnet: text)
        model.setTrigger(t.isEmpty ? nil : t, for: profile.name)
    }

    /// 用目前的網路：服務與 gateway 所在的 /24
    private func useCurrent() {
        guard let n = model.network else { return }
        var text = ""
        if let gw = n.gateway.flatMap({ IPv4.parse($0) }) { text = IPv4.string(gw & 0xFFFF_FF00) + "/24" }
        subnet = text
        save(service: n.service, subnet: text)
    }
}

// MARK: 網路變化與通知


extension RoutesModel {
    /// 網路變化後等 2 秒（讓 DHCP、路由表穩定）再比對；連續變化只算最後一次
    func startWatching() {
        let monitor = NWPathMonitor()
        var pending: Task<Void, Never>?
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                pending?.cancel()
                pending = Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    await self?.networkChanged()
                }
            }
        }
        monitor.start(queue: .main)
        // ponytail: monitor 跟著 App 存活，不另外停止
        watcher = monitor
    }
}

/// 偵測到符合的網路時跳 macOS 通知；按「套用…」會打開本機路由頁並列出要執行的指令
@MainActor final class RouteNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RouteNotifier()
    var onApply: ((String) -> Void)?
    var onQuality: (() -> Void)?
    private let center = UNUserNotificationCenter.current()

    override private init() {
        super.init()
        center.delegate = self
        let apply = UNNotificationAction(identifier: "apply", title: String(localized: "套用…"), options: [.foreground])
        let skip = UNNotificationAction(identifier: "skip", title: String(localized: "略過"))
        center.setNotificationCategories([UNNotificationCategory(identifier: "routeProfile", actions: [apply, skip], intentIdentifiers: [])])
    }

    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(profile: String, service: String, gateway: String?) {
        requestAuthorization()
        let c = UNMutableNotificationContent()
        c.title = String(localized: "偵測到「\(profile)」的網路")
        c.body = String(localized: "\(service) 的 gateway 是 \(gateway ?? "—")。要套用設定檔「\(profile)」嗎？")
        c.categoryIdentifier = "routeProfile"
        c.userInfo = ["profile": profile]
        center.add(UNNotificationRequest(identifier: "routeProfile", content: c, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let site = response.notification.request.content.userInfo["qualitySite"] as? String {
            await MainActor.run { if site == SiteCatalog.shared.currentID { onQuality?() } }
            return
        }
        guard let name = response.notification.request.content.userInfo["profile"] as? String else { return }
        let id = response.actionIdentifier
        guard id == "apply" || id == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run {
            NSApp.activate()
            onApply?(name)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner] }
}
