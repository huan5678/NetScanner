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

    var body: some View {
        Form {
            orderSection
            serviceSection
            tableSection
        }
        .formStyle(.grouped)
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

    private var orderSection: some View {
        Section {
            ForEach(Array(model.services.enumerated()), id: \.element.id) { i, s in
                HStack {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(s.name)
                    if let d = s.device { Text(d).font(.callout.monospaced()).foregroundStyle(.secondary) }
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
                Button("套用順序…") { model.confirmOrder() }.disabled(!model.orderChanged)
            }
        } header: {
            Text("服務順序")
        } footer: {
            Text("連上的服務中，排最前面且有 Router 的負責預設對外。例如讓 Wi-Fi 對外，就把 Wi-Fi 排在有線網路前面。")
                .foregroundStyle(.secondary)
        }
    }

    private var serviceSection: some View {
        Section {
            Picker("服務", selection: $model.service) {
                ForEach(model.services) { Text($0.name).tag(Optional($0.name)) }
            }
            Picker("IPv4", selection: $model.config.manual) {
                Text("DHCP").tag(false)
                Text("手動").tag(true)
            }
            .pickerStyle(.segmented)
            if model.config.manual {
                TextField("IP 位址", text: $model.config.ip, prompt: Text(verbatim: "10.10.1.50"))
                TextField("子網路遮罩", text: $model.config.mask, prompt: Text(verbatim: "255.255.255.0"))
                TextField("Router", text: $model.config.router, prompt: Text(verbatim: "10.10.1.1"))
            } else {
                LabeledContent("IP 位址", value: model.config.ip.isEmpty ? "—" : model.config.ip)
                LabeledContent("Router", value: model.config.router.isEmpty ? "—" : model.config.router)
            }

            LabeledContent("靜態路由") {
                Button("新增路由") { model.addRow() }
            }
            ForEach($model.rows) { $r in
                HStack {
                    TextField("目的網段", text: $r.destination, prompt: Text(verbatim: "10.0.0.0"))
                    TextField("子網路遮罩", text: $r.mask, prompt: Text(verbatim: "255.0.0.0"))
                    TextField("Gateway", text: $r.gateway, prompt: Text(verbatim: "10.10.1.1"))
                    Button { model.rows.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("移除這條路由")
                }
                .labelsHidden()
                .font(.body.monospaced())
            }
            HStack {
                Spacer()
                Button("還原") { Task { await model.loadService() } }.disabled(!model.serviceChanged)
                Button("套用…") { model.confirmService() }.disabled(!model.serviceChanged)
            }
        } header: {
            Text("服務設定")
        } footer: {
            Text("靜態路由會一直保存，這個服務連上時自動生效。例如內部網段 10.0.0.0／255.0.0.0 走有線網路的 Gateway。")
                .foregroundStyle(.secondary)
        }
    }

    private var tableSection: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("目的地"); Text("Gateway"); Text("Flags"); Text("介面")
                }
                .foregroundStyle(.secondary)
                ForEach(shownTable) { r in
                    GridRow {
                        Text(r.destination); Text(r.gateway); Text(r.flags); Text(r.netif)
                    }
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                }
            }
        } header: {
            HStack {
                Text("目前的路由表")
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                Button("重新整理") { Task { await model.reload() } }.help("重新讀取（⌘R）")
            }
        } footer: {
            Text("VPN 連線時可能覆蓋這些路由。").foregroundStyle(.secondary)
        }
    }
}
