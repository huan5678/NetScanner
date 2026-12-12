import ScannerCore
import SwiftUI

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
        let p = RouteProfile(name: name, order: services.map(\.name), configs: now.configs, routes: now.routes)
        if let i = profiles.firstIndex(where: { $0.name == name }) { profiles[i] = p } else { profiles.append(p) }
        profile = name
        notice = String(localized: "已把目前的設定存成「\(name)」")
    }

    func deleteProfile() {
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

    @State private var naming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    private var profileSection: some View {
        Panel(title: "設定檔", footer: "把服務順序、各服務的 IP 設定和靜態路由存成一組，例如「公司」「家裡」，之後一鍵切換。套用前會列出要執行的指令。") {
            if model.profiles.isEmpty {
                Text("還沒有設定檔。先把下面的順序與服務設定調好，再按「存成設定檔…」。").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Picker("設定檔", selection: $model.profile) {
                        ForEach(model.profiles) { Text($0.name).tag(Optional($0.name)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("刪除") { confirmDelete = true }.disabled(model.profile == nil)
                    Spacer()
                    Button("存成設定檔…") { newName = model.profile ?? ""; naming = true }
                    Button("套用設定檔…") { Task { await model.confirmProfile() } }
                        .buttonStyle(AccentButtonStyle()).disabled(model.profile == nil)
                }
            }
            if model.profiles.isEmpty {
                HStack { Spacer(); Button("存成設定檔…") { newName = ""; naming = true } }
            }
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
