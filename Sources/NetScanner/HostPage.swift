import AppKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

/// 把表格存成 CSV（UTF-8 BOM，Excel 可直接開）
@MainActor func saveCSV(name: String, header: [String], rows: [[String]]) throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    let text = "\u{FEFF}" + ([header] + rows).map { $0.map(q).joined(separator: ",") }.joined(separator: "\n") + "\n"
    try text.write(to: url, atomically: true, encoding: .utf8)
}

/// 卡片按鈕：滑鼠移上去稍微變亮，按下去縮一點，讓人感覺到有按到
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Card(configuration: configuration) }

    private struct Card: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .overlay(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(hovering ? 0.04 : 0)).allowsHitTesting(false))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// 表單裡的輸入欄：白底加外框、文字靠左，跟區塊背景和唯讀數值分得開
struct InputFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            // 白底（深色模式是系統的文字輸入底色）加明顯外框
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.55)))
    }
}

extension View {
    /// 標籤放在輸入框外面（左邊），框裡只有可以輸入的值
    func formRow(_ title: LocalizedStringKey) -> some View {
        LabeledContent { labelsHidden() } label: { Text(title) }
    }
}

enum StepState: Equatable {
    case idle, running, done(String), failed(String)
    case progress(String)   // 執行中，並說明進度（例如輪詢次數）

    var color: Color {
        switch self {
        case .idle: .secondary
        case .running, .progress: Theme.accent
        case .done: .green
        case .failed: .red
        }
    }
}

/// 一台主機的三個步驟；切到別台再回來時結果還在
@Observable @MainActor final class HostSession {
    /// 三個獨立的工具，各自執行，沒有先後順序
    enum Step: Int, CaseIterable {
        case ports = 1, snmp, modbus, trace, traffic
        var title: LocalizedStringKey {
            switch self { case .ports: "Port"; case .snmp: "SNMP"; case .modbus: "Modbus"; case .trace: "Trace"; case .traffic: "Traffic" }
        }
        var runTitle: LocalizedStringKey {
            switch self { case .ports: "掃描 Port"; case .snmp: "開始 Walk"; case .modbus: "讀取"; case .trace: "開始追蹤"; case .traffic: "開始監看" }
        }
        /// 「所有主機」指令列上對應的指令
        var command: String {
            switch self { case .ports: "port"; case .snmp: "snmp"; case .modbus: "modbus"; case .trace: "trace"; case .traffic: "traffic" }
        }
    }

    var step = Step.ports {
        didSet { if step != .modbus { modbus.preview = nil } }
    }
    var portsText = ""          // 只改這台時才填；留白用「所有主機」頁的設定
    var portState = StepState.idle
    var editingSNMP = false     // SNMP 連線設定視窗是否開著
    let snmp = SNMPStep()
    let modbus: ModbusStep

    init(policy: SitePolicy) { modbus = ModbusStep(policy: policy) }
    let trace = TraceStep()
    let traffic = TrafficStep()
    private(set) var task: Task<Void, Never>?

    var busy: Bool { task != nil }

    /// 同一台主機一次只做一件事；已經在跑就不接受，回傳 false 讓呼叫端提示
    @discardableResult
    func perform(_ op: @escaping @MainActor () async -> Void) -> Bool {
        guard modbus.policy.online, task == nil else { return false }
        task = Task {
            if modbus.policy.online && !Task.isCancelled { await op() }
            task = nil
        }
        return true
    }

    func stop() { task?.cancel() }
}

// MARK: SNMP 步驟

struct WalkRow: Identifiable {
    let id: Int
    let oid: OID
    let value: SNMPValue
}

@Observable @MainActor final class SNMPStep {
    var creds = SNMPCredentials() {
        didSet { if creds != oldValue { metrics.reset() } }
    }
    var rootText = "1.3.6.1.2.1"   // mib-2（規格的預設值）
    var remember = true
    var rows: [WalkRow] = []
    let metrics = MetricSession()
    var state = StepState.idle
    private(set) var savedInKeychain = false
    @ObservationIgnored private var loadedAccount: String?
    #if QA
    @ObservationIgnored private let store = CredentialStore(service: "local.netscanner.qa.snmp")
    #else
    @ObservationIgnored private let store = CredentialStore()
    #endif

    func canUse(account: String?) -> Bool { loadedAccount == nil || loadedAccount == account }

    func invalidate() {
        loadedAccount = nil
        metrics.reset()
        creds = SNMPCredentials()
        savedInKeychain = false
    }

    /// 第一次打開這台時從 Keychain 帶入設定。
    /// 在背景讀：重新編譯後 macOS 會跳出鑰匙圈存取詢問，在主執行緒讀會讓整個視窗卡到使用者回應為止。
    func load(account: String?) async {
        guard loadedAccount != account else { return }
        if loadedAccount != nil {
            creds = SNMPCredentials()
            savedInKeychain = false
        }
        loadedAccount = account
        guard let account else { return }
        let store = store
        let saved = await Task.detached { store.load(SNMPCredentials.self, account: account) }.value
        // 讀取期間使用者已經手動改過設定就不覆蓋
        guard loadedAccount == account else { return }
        if Task.isCancelled { loadedAccount = nil; return }
        if let saved, creds == SNMPCredentials() {
            creds = saved
            savedInKeychain = true
        }
    }

    func forget(account: String?) {
        guard let account else { return }
        loadedAccount = nil
        let store = store
        Task.detached { store.delete(account: account) }
        creds = SNMPCredentials()
        savedInKeychain = false
    }

    var summary: String {
        switch creds.version {
        case .v3:
            let auth = creds.auth?.rawValue ?? String(localized: "無驗證")
            let priv = creds.auth == nil ? nil : creds.priv?.rawValue
            return (["v3", creds.user, auth] + [priv].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
        default:
            return "\(creds.version.rawValue) · community"
        }
    }

    func run(ip: String, account: String?, device: String? = nil) async {
        metrics.reset()
        guard let host = IPv4.parse(ip) else { state = .failed(String(localized: "主機必須是 IPv4 位址")); return }
        guard let root = OID(rootText) else { state = .failed(String(localized: "OID 格式不正確")); return }
        if creds.auth == nil { creds.priv = nil }
        rows = []
        state = .running
        let creds = creds, start = Date()
        var buffer: [WalkRow] = []
        var n = 0
        do {
            for try await vb in SNMPClient.walkStream(host: host, credentials: creds, root: root) {
                buffer.append(WalkRow(id: n, oid: vb.oid, value: vb.value))
                n += 1
                if buffer.count >= 200 { rows += buffer; buffer.removeAll() }   // 分批更新，避免上萬筆時逐筆重繪
            }
            rows += buffer
            if Task.isCancelled { state = .failed(String(localized: "已停止")); return }
            state = .done(String(localized: "\(n) 筆 · \(elapsed(since: start))"))
            if let device { metrics.capture(rows, key: device, time: Date()) }
            if remember, n > 0, let account, loadedAccount == account {
                do {
                    // 在背景存：macOS 可能跳出鑰匙圈存取詢問，在主執行緒存會讓整個視窗卡到使用者回應
                    let store = store
                    try await Task.detached { try store.save(creds, account: account) }.value
                    savedInKeychain = true
                } catch {
                    // 存不進去就照實說，不要讓設定欄寫「已存在鑰匙圈」
                    savedInKeychain = false
                    state = .done(String(localized: "\(n) 筆 · \(elapsed(since: start)) · 沒能存進鑰匙圈：\(error.localizedDescription)"))
                }
            }
        } catch {
            rows += buffer
            // 已經收到資料時講清楚是「中途」斷掉，不是完全沒回應
            state = .failed(n == 0 ? error.localizedDescription
                            : String(localized: "收到 \(n) 筆後中斷：\(error.localizedDescription)"))
        }
    }
}

// MARK: Modbus 步驟

@Observable @MainActor final class ModbusStep {
    enum WriteTarget: String, CaseIterable { case coils = "Coils", holding = "Holding Registers" }
    struct UnitRow: Identifiable { let unit: UInt8; let status: String; var id: UInt8 { unit } }
    struct PendingWrite {
        let target: WriteTarget
        let address: Int
        let values: [UInt16]
        let ticket: UUID
    }

    let policy: SitePolicy
    init(policy: SitePolicy) { self.policy = policy }

    var port: UInt16 = 502
    var unit: UInt8 = 1
    // 讀取
    var table = ModbusTable.holdingRegisters
    var start = 0
    var count = 10
    var format = ModbusFormat.uint16
    var wordSwap = false
    var rows: [ModbusFormat.Row] = []
    private(set) var reportSample: (time: Date, ip: String)?
    private var lastRegs: [UInt16] = []
    private var lastStart = 0
    var preview: RegisterPreview?
    var canPreview: Bool { !lastTable.isBits && !lastRegs.isEmpty }

    func openPreview() {
        guard canPreview else { return }
        let selected = trend.flatMap { t in
            trendSelected.flatMap { t.addresses.indices.contains($0) ? t.addresses[$0] : nil }
        } ?? labelAddress
        preview = RegisterPreview(registers: lastRegs, start: lastStart, selected: selected)
    }

    #if QA
    func previewDemo(address: Int, wide: Bool) {
        lastRegs = [0x42F6, 0xCC41, 0, 0x8001, 0x4039, 0x8000, 0, 0, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF]
        lastStart = 100
        start = lastStart
        count = lastRegs.count
        labels = [101: ModbusLabel(name: "溫度"), 103: ModbusLabel(name: "狀態字"), 104: ModbusLabel(name: "累計量")]
        labelAddress = address
        reformat()
        openPreview()
        preview?.wide = wide
    }
    #endif

    private(set) var lastTable = ModbusTable.holdingRegisters
    // 多筆寫入
    var writeTarget = WriteTarget.holding
    var writeStart = 0
    var writeText = ""
    var writeArmed = false
    var pendingWrite: PendingWrite?   // 等使用者在對話框確認
    // Unit ID 掃描、裝置識別
    var unitRange = "1-247"
    var units: [UnitRow] = []
    var identity: String?
    var state = StepState.idle
    // 輪詢
    var polling = false              // 設定欄的開關：執行鈕變成「開始輪詢」
    var pollInterval = 0.5
    private(set) var isPolling = false
    var trend: ModbusTrend?          // 有值就顯示趨勢；下一次一般讀取會清掉
    var trendSelected: Int?
    var chartAddresses: Set<Int> = []
    var freshnessCycles = 3
    var cursor: Date?
    var showingEvents = false
    private(set) var paused = false
    private var generation = UUID()

    func togglePause() {
        guard isPolling else { return }
        paused.toggle()
        generation = UUID()
        if paused { trend?.pause(at: Date()) }
    }

    func source(ip: String) -> ModbusTrend.Source {
        .init(siteID: SiteCatalog.shared.currentID, hostKey: labelHost, ip: ip, port: port,
              unit: unit, table: table, interval: pollInterval)
    }

    func resetCharts() {
        chartAddresses = Set(trend.map { Array($0.addresses.prefix(3)) } ?? [])
        trendSelected = chartAddresses.isEmpty ? nil : 0
        labelAddress = trend?.addresses.first
        cursor = nil
    }
    // 位址標籤：依「主機 + 讀取時的 Unit ID + 資料表」記住
    var templatesOpen = false
    #if QA
    var templateDemo = false
    #endif
    var labelHost = ""
    var labels: [Int: ModbusLabel] = [:]
    var labelAddress: Int?           // 設定欄正在編輯的位址（跟著表格選取）
    private(set) var lastUnit: UInt8 = 1

    func loadLabels() {
        labels = labelHost.isEmpty ? [:] : ModbusLabels.load(host: labelHost, unit: lastUnit, table: lastTable)
    }

    func setLabel(_ label: ModbusLabel?, at address: Int) {
        var updated = label
        let removedEncoding = updated == nil && labels[address]?.encoding != nil
        if removedEncoding && isPolling { return }
        updated?.encoding = labels[address]?.encoding
        labels[address] = updated
        ModbusLabels.save(labels, host: labelHost, unit: lastUnit, table: lastTable)
        if removedEncoding { refreshPoints() }
    }

    /// 這個位址最近一次讀到的原始數字（給設定欄預覽換算）
    func latestRaw(_ address: Int) -> Double? {
        rows.first { $0.address == address }.flatMap(ModbusTrend.number)
    }

    private func client(_ ip: String, ticket: UUID? = nil) throws -> ModbusClient {
        guard let host = IPv4.parse(ip) else { throw ModbusError.invalid(String(localized: "主機必須是 IPv4 位址")) }
        return ModbusClient(host: host, port: port, gate: policy.gate, writeTicket: ticket)
    }

    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try work() }.value
    }

    func read(ip: String) async {
        reportSample = nil
        state = .running
        lastRegs = []
        rows = []
        trend = nil
        do {
            guard (0...65535).contains(start) else { throw ModbusError.invalid(String(localized: "位址要在 0～65535")) }
            let c = try client(ip), table = table, unit = unit, start = start, count = count
            let regs = try await background { try c.read(table, unit: unit, start: UInt16(start), count: count) }
            lastRegs = regs
            reportSample = (Date(), ip)
            lastStart = start
            lastTable = table
            lastUnit = unit
            loadLabels()
            reformat()
            state = .done(String(localized: "讀到 \(regs.count) 個值 · unit \(String(unit))"))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func reformat() {
        guard !isPolling else { return }
        if let trend {
            self.trend = trend.reformatted(format: lastTable.isBits ? .uint16 : format, wordSwap: wordSwap, start: lastStart, labels: labels)
            resetCharts()
        }
        rows = (lastTable.isBits ? ModbusFormat.uint16 : format).pointRows(lastRegs, start: lastStart, wordSwap: wordSwap, labels: labels)
    }

    func refreshPoints() {
        loadLabels()
        reformat()
    }

    /// 每輪綁定原始設備與讀取設定。暫停或取消後收到的結果不列入事件。
    func poll(ip: String) async {
        reportSample = nil
        trend = nil
        lastRegs = []
        rows = []
        let started = Date()
        do {
            guard (0...65535).contains(start), (1...table.maxRead).contains(count), start + count <= 65536 else {
                throw ModbusError.invalid(String(localized: "位址範圍或數量無效。"))
            }
            let c = try client(ip), table = table, unit = unit, start = start, count = count
            let fmt = table.isBits ? ModbusFormat.uint16 : format, swap = wordSwap
            lastStart = start
            lastTable = table
            lastUnit = unit
            loadLabels()
            let definitions = labels
            let initial = fmt.pointRows([UInt16](repeating: 0, count: count), start: start, wordSwap: swap, labels: definitions)
            guard !initial.isEmpty else { throw ModbusError.invalid(String(localized: "位址範圍或數量無效。")) }
            trend = ModbusTrend(addresses: initial.map(\.address), source: source(ip: ip), registerStart: start)
            resetCharts()
            showingEvents = false
            paused = false
            isPolling = true
            defer { isPolling = false; paused = false }
            while !Task.isCancelled && policy.online {
                if paused {
                    try? await Task.sleep(for: .milliseconds(150))
                    continue
                }
                let t = Date(), ticket = generation
                do {
                    let regs = try await background { try c.read(table, unit: unit, start: UInt16(start), count: count) }
                    guard !Task.isCancelled, policy.online, ticket == generation else { continue }
                    lastRegs = regs
                    rows = fmt.pointRows(regs, start: start, wordSwap: swap, labels: definitions)
                    trend?.record(Date(), regs: regs, rows: rows)
                } catch let error as ModbusError {
                    guard !Task.isCancelled, policy.online, ticket == generation else { continue }
                    if case .invalid = error { throw error }
                    trend?.record(Date(), regs: nil, rows: nil, error: error)
                }
                if let status = trend?.reads.last?.status, let source = trend?.source,
                   source.siteID == SiteCatalog.shared.currentID {
                    Monitoring.shared.quality.alertCenter.receive(AlertSignal(.modbus,
                        key:"\(source.hostKey)/\(source.unit)/\(source.port)/\(source.table.rawValue)",target:"\(ip) · U\(source.unit)",
                        ip:IPv4.parse(ip),at:Date(),unhealthy:status.failed,detail:status.title,interval:source.interval))
                }
                state = .running
                let wait = pollInterval - Date().timeIntervalSince(t)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
            guard let tr = trend else { return }
            state = .done(String(localized: "已停止輪詢 · 共 \(tr.total) 次 · 讀取失敗 \(tr.failures) 次 · \(elapsed(since: started))"))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func exportTrendCSV() {
        guard let trend, !chartAddresses.isEmpty else { return }
        do {
            let header = [String(localized: "時間"), "IP", "Port", "Unit ID", String(localized: "資料表"),
                          String(localized: "位址"), String(localized: "名稱"), String(localized: "倍率"),
                          String(localized: "偏移"), String(localized: "單位"), String(localized: "原始值"),
                          String(localized: "值"), String(localized: "換算值"), String(localized: "通訊事件")]
            try saveCSV(name: "modbus-poll.csv", header: header,
                        rows: trend.eventCSV(selected: chartAddresses, labels: labels,
                                             format: lastTable.isBits ? .uint16 : format, wordSwap: wordSwap, start: lastStart))
        } catch { state = .failed(error.localizedDescription) }
    }

    /// 多筆寫入：解析後交給對話框確認
    func prepareWrite() {
        guard writeArmed, !isPolling, policy.canWrite, let ticket = policy.gate.ticket else { return }
        do {
            guard (0...65535).contains(writeStart) else { throw ModbusError.invalid(String(localized: "位址要在 0～65535")) }
            pendingWrite = PendingWrite(target: writeTarget, address: writeStart,
                                        values: try ModbusFormat.parseValues(writeText, coils: writeTarget == .coils), ticket: ticket)
        } catch { state = .failed(error.localizedDescription) }
    }

    func write(ip: String, _ w: PendingWrite) async {
        let action: SitePolicy.Action = w.values.count == 1 ? .single : .multiple
        guard !Task.isCancelled, policy.canWrite, policy.gate.ticket == w.ticket else {
            policy.record(action, .denied)
            state = .failed(String(localized: "案場政策已限制此操作。"))
            return
        }
        state = .running
        do {
            let c = try client(ip, ticket: w.ticket), unit = unit, addr = UInt16(w.address), coils = w.target == .coils, values = w.values
            try await background {
                switch (coils, values.count) {
                case (true, 1): try c.writeCoil(unit: unit, address: addr, values[0] == 1)
                case (true, _): try c.writeCoils(unit: unit, start: addr, values.map { $0 == 1 })
                case (false, 1): try c.writeRegister(unit: unit, address: addr, values[0])
                case (false, _): try c.writeRegisters(unit: unit, start: addr, values)
                }
            }
            policy.record(action, .success)
            guard policy.online, !Task.isCancelled else { state = .done(String(localized: "已停止")); return }
            // 寫完讀回確認
            table = coils ? .coils : .holdingRegisters
            start = w.address
            count = values.count
            writeArmed = false
            await read(ip: ip)
            if case .done = state { state = .done(String(localized: "已寫入 \(values.count) 個值，下方為讀回的結果")) }
        } catch {
            policy.record(action, .failure)
            state = .failed(error.localizedDescription)
        }
    }

    func identify(ip: String) async {
        do {
            let c = try client(ip), unit = unit
            let ids = try await background { try c.deviceIdentification(unit: unit) }
            let names = [0: String(localized: "廠商"), 1: String(localized: "產品代碼"), 2: String(localized: "版本")]
            identity = ids.isEmpty ? String(localized: "裝置沒有提供識別資訊")
                : ids.keys.sorted().map { "\(names[Int($0)] ?? "#\($0)")：\(ids[$0]!)" }.joined(separator: " · ")
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func scanUnits(ip: String) async {
        do {
            let list = try ModbusFormat.parseUnits(unitRange)
            let c = try client(ip)
            units = []
            for u in list {
                if Task.isCancelled { break }
                state = .done(String(localized: "掃描 unit \(String(u))…"))
                switch await Task.detached(operation: { c.probeUnit(u) }).value {
                case .responds: units.append(UnitRow(unit: u, status: String(localized: "有回應")))
                case .exception(let code): units.append(UnitRow(unit: u, status: String(localized: "例外 \(Int(code))（裝置存在）")))
                case .absent: break
                }
                try? await Task.sleep(for: .milliseconds(50))   // 間隔一下，避免壓垮老舊設備
            }
            state = .done(String(localized: "找到 \(units.count) 個 unit"))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

// MARK: 主機頁

struct HostPageView: View {
    @Bindable var model: AppModel
    let key: String
    let search: String
    @Binding var showInspector: Bool

    var body: some View {
        if let h = model.host(for: key) {
            let s = model.session(for: key)
            let account = model.account(for: key)
            page(h, s)
                .task(id: account) {
                    let labelHost = model.site.key(h.favoriteKey)
                    if s.modbus.labelHost != labelHost { s.modbus.labelHost = labelHost; s.modbus.loadLabels() }
                    await s.snmp.load(account: account)
                }
                .sheet(isPresented: Binding(get: { s.editingSNMP }, set: { s.editingSNMP = $0 })) {
                    SNMPSettingsSheet(step: s.snmp, hostName: model.displayName(h), verified: account != nil) { s.snmp.forget(account: account) }
                }
                .alert("確定要寫入嗎？",
                       isPresented: Binding(get: { s.modbus.pendingWrite != nil }, set: { if !$0 { s.modbus.pendingWrite = nil } }),
                       presenting: s.modbus.pendingWrite) { w in
                    // 預設按鈕（Return）是「取消」，避免一個 Enter 就寫進設備
                    Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
                    Button("寫入", role: .destructive) {
                        // 同一台主機一次只做一件事：正在讀取或掃描時不能偷偷丟掉這次寫入
                        if !s.perform({ await s.modbus.write(ip: h.ip, w) }) {
                            s.modbus.state = .failed(String(localized: "正在執行其他動作，這次寫入沒有送出。等它完成（或按「停止」）後再寫一次。"))
                        }
                    }
                } message: { w in
                    Text("\(h.ip) unit \(String(s.modbus.unit))：\(w.target.rawValue) 位址 \(String(w.address))～\(String(w.address + w.values.count - 1))，共 \(w.values.count) 個值：\(w.values.prefix(20).map(String.init).joined(separator: ", "))\(w.values.count > 20 ? "…" : "")")
                }
        } else {
            ContentUnavailableView("找不到這台主機", systemImage: "questionmark.circle",
                                   description: Text("重新掃描網段後再試一次。"))
        }
    }

    private func page(_ h: ScanHost, _ s: HostSession) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let tail = "." + (h.ip.split(separator: ".").last.map(String.init) ?? "")
            let details = model.devices[h]
            let decoding = s.step == .modbus && s.modbus.preview != nil
            let editing = model.deviceDraft?.matches(h) == true
            PageHeading(command: "open", title: details.name(for: h).map { "\(tail)  \($0)" } ?? h.ip,
                        detail: [h.ip, details.alias.isEmpty ? nil : h.name, h.mac, h.vendor].compactMap { $0 }.joined(separator: " · ")) {
                Button {
                    if editing { model.deviceDraft = nil } else { model.editDevice(h) }
                } label: {
                    Label(editing ? LocalizedStringKey("取消") : "編輯設備資料", systemImage: editing ? "chevron.down" : "pencil")
                        .labelStyle(.iconOnly)
                }
                .disabled(decoding)
                .help(editing ? LocalizedStringKey("取消") : "編輯設備資料")
                let starred = model.favoriteKey(for: h) != nil
                Button { model.toggleFavorite(h) } label: {
                    Label(starred ? LocalizedStringKey("我的最愛") : "加入最愛", systemImage: starred ? "star.fill" : "star")
                        .contentTransition(.symbolEffect(.replace))
                }
                .labelStyle(.iconOnly)
                .animation(.easeOut(duration: 0.2), value: starred)
                .help(starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                if let mac = h.mac {
                    Button { model.wake(mac: mac, ip: h.ipValue) } label: { Label("喚醒", systemImage: "power") }
                        .labelStyle(.iconOnly)
                        .disabled(!model.policy.canWrite)
                        .help("送出 Wake-on-LAN 封包；在「所有主機」的指令列可以打 wake \(tail)")
                }
            }
            if let n = model.wakeNote, n.mac == h.mac {
                Text(n.text).font(.callout).foregroundStyle(n.failed ? Theme.accent : .secondary)
            }

            let summary = ([details.location, details.assetID] + details.tags.map { "#\($0)" } + [details.notes])
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if !editing, !decoding, !summary.isEmpty || details.webURL != nil {
                HStack {
                    if !summary.isEmpty {
                        Text(verbatim: summary).lineLimit(1).help(summary).textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                    if let url = details.webURL {
                        Link(destination: url) {
                            Label("管理網址", systemImage: "arrow.up.right.square")
                        }
                        .disabled(!model.policy.online).fixedSize().help(url.absoluteString)
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }

            // 工具各自保留狀態，編輯設備時仍可停止監測。
            HStack(spacing: 12) {
                Picker("工具", selection: Binding(get: { s.step }, set: { s.step = $0 })) {
                    ForEach(HostSession.Step.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(editing)
                .help("⌘1 Port · ⌘2 SNMP · ⌘3 Modbus · ⌘4 Trace · ⌘5 Traffic")
                Spacer(minLength: 8)
                if s.busy {
                    Button(s.modbus.isPolling ? LocalizedStringKey("停止輪詢") : s.trace.isTracing ? "停止追蹤" : s.traffic.isMonitoring ? "停止監看" : "停止", systemImage: "stop.fill", action: s.stop)
                        .fixedSize()
                } else if !editing && !decoding && !(s.step == .modbus && s.modbus.templatesOpen) && !(s.step == .snmp && s.snmp.metrics.visible) {
                    Button { model.run(key: key) } label: {
                        Label(s.step == .modbus && s.modbus.polling ? LocalizedStringKey("開始輪詢") : s.step.runTitle, systemImage: "play.fill")
                    }
                        .buttonStyle(AccentButtonStyle())
                        .fixedSize()
                        .disabled(!model.policy.online)
                        .help("執行目前這個工具（⌘↩）；在「所有主機」的指令列可以打 \(s.step.command) \(tail)")
                }
            }

            // 狀態獨立一行：跟工具切換、執行鈕擠在同一列時，窄視窗會被截成「沒偵…執行」
            HStack {
                if decoding {
                    Text("唯讀預覽 · 固定在開啟時的最近成功讀值").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("結束比對") { s.modbus.preview = nil }
                } else {
                    if s.step == .modbus && s.modbus.templatesOpen {
                        Text("點位比對").font(.headline)
                        Spacer()
                    } else {
                        ToolStatus(state: state(s), hint: hint(h, s))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if s.step == .traffic, s.traffic.draft == nil, let selected = s.traffic.selected,
                       let port = s.traffic.ports.first(where: { $0.index == selected }) {
                        Button("網路拓樸") {
                            model.portFocus = (h.favoriteKey, s.traffic.layout.slot(for: port.id))
                        }
                    }
                    if s.step == .snmp && !editing {
                        Button(s.snmp.metrics.visible ? LocalizedStringKey("返回結果") : "自訂監測") {
                            s.snmp.metrics.visible.toggle()
                        }.disabled(s.busy)
                    }
                    if !s.busy && !editing {
                        if s.step == .modbus, let sample = s.modbus.reportSample, !s.modbus.templatesOpen,
                           sample.ip == h.ip, !s.modbus.rows.isEmpty {
                            SaveEvidenceButton(archive: model.evidence) {
                                let mb = s.modbus
                                return ReportEvidence(siteID: model.site.id, kind: .modbus,
                                    source: "\(sample.ip) · Unit \(mb.lastUnit) · \(mb.lastTable.rawValue)",
                                    time: sample.time, readings: mb.rows.map { row in
                                        let label = mb.labels[row.address]
                                        let value = ModbusTrend.number(row).map { label?.apply($0) ?? $0 }
                                        return .init("\(row.address) " + (label?.name ?? ""), value: value,
                                                     unit: label?.unit ?? "", time: sample.time)
                                    })
                            }
                        } else if s.step == .traffic, let time = s.traffic.history.health.lastAttempt,
                                  s.traffic.reportIP == h.ip, !s.traffic.interfaces.isEmpty {
                            SaveEvidenceButton(archive: model.evidence) {
                                let health = s.traffic.history.health
                                return ReportEvidence(siteID: model.site.id, kind: .traffic, source: h.ip + " · IF-MIB · 5 min",
                                    time: time, readings: s.traffic.interfaces.map { item in
                                        let errors = health.sum(item.index, .inErrors, .outErrors)
                                        return .init("ifIndex \(item.index)", value: errors.map(Double.init),
                                                     status: errors == nil ? .unset : nil, time: time)
                                    })
                            }
                        }
                    }
                    if s.step == .modbus && !editing {
                        Button(s.modbus.templatesOpen ? LocalizedStringKey("結束比對") : "點位範本") { s.modbus.templatesOpen.toggle() }.disabled(s.busy)
                    }
                    if s.step == .modbus && !editing && s.modbus.canPreview && !s.modbus.templatesOpen {
                        Button("解碼比對") { s.modbus.openPreview() }
                            .disabled(s.busy && !s.modbus.isPolling)
                    }
                }
            }

            if !decoding, case .failed(let message) = state(s) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.accent)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .help(message)
            }

            Group {
                if let draft = model.deviceDraft, editing {
                    ScrollView { DeviceEditor(model: model, draft: draft, compact: true) }
                } else {
                    results(h, s)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(24)
    }

    @ViewBuilder private func results(_ h: ScanHost, _ s: HostSession) -> some View {
        switch s.step {
        case .ports:
            Table(h.ports) {
                TableColumn("Port") { p in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: "\(p.port)").font(Theme.mono(15, .bold))
                        Text(verbatim: p.transport.rawValue).font(Theme.mono(11)).foregroundStyle(.secondary)
                    }
                }
                .width(min: 80, ideal: 96)
                TableColumn("服務") { p in Text(p.service) }.width(min: 80, ideal: 120)
                TableColumn("Banner") { p in Text(p.banner ?? "—").font(Theme.mono(12)).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            .alternatingRowBackgrounds(.disabled)
            .stepFrame()
        case .snmp:
            if s.snmp.metrics.visible {
                MetricView(model: model, host: h, key: key, session: s, monitor: s.snmp.metrics)
            } else { SNMPResults(step: s.snmp, search: search, ip: h.ip) }
        case .modbus:
            if s.modbus.templatesOpen {
                PointTemplateView(model: model, step: s.modbus, host: h).id(h.favoriteKey)
            } else if let preview = s.modbus.preview { RegisterPreviewView(preview: preview, labels: s.modbus.labels, search: search) }
            else if let trend = s.modbus.trend { ModbusTrendView(step: s.modbus, trend: trend, host: h, model: model) }
            else { ModbusResults(step: s.modbus, search: search) }
        case .trace: TraceResults(step: s.trace)
        case .traffic: TrafficResults(step: s.traffic)
        }
    }

    private func state(_ s: HostSession) -> StepState {
        switch s.step {
        case .ports: return s.portState
        case .snmp: return s.snmp.metrics.running ? .progress(String(localized: "自訂監測")) : s.snmp.state
        case .modbus:
            if s.modbus.paused { return .progress(String(localized: "已暫停")) }
            if s.modbus.isPolling, let t = s.modbus.trend {
                return .progress(String(localized: "輪詢中 · 每 \(ModbusTrendView.label(s.modbus.pollInterval)) · 第 \(t.total) 次 · 讀取失敗 \(t.failures) 次"))
            }
            return s.modbus.state
        case .trace:
            if s.trace.isTracing, s.trace.continuous, s.trace.rounds > 0 {
                return .progress(String(localized: "持續追蹤中 · 每 \(Int(s.trace.interval)) 秒 · 第 \(s.trace.rounds) 輪"))
            }
            return s.trace.state
        case .traffic:
            if s.traffic.isMonitoring, s.traffic.history.reads > 0 {
                let h = s.traffic.history
                return .progress(String(localized: "監看中 · 每 \(Int(s.traffic.interval)) 秒 · 第 \(h.reads) 次 · 讀取失敗 \(h.failures) 次 · \(h.wide ? "64" : "32") 位元計數器"))
            }
            return s.traffic.state
        }
    }

    /// 還沒執行時的一行說明：要掃什麼、這台有沒有偵測到對應的 port
    private func hint(_ h: ScanHost, _ s: HostSession) -> String {
        switch s.step {
        case .ports:
            return s.portsText.isEmpty ? String(localized: "用「所有主機」的 Port 設定") : s.portsText
        case .snmp:
            let open = h.ports.contains { $0.port == 161 && $0.transport == .udp }
            return open ? "\(s.snmp.rootText) · \(s.snmp.summary)" : String(localized: "沒偵測到 161/udp，仍可執行")
        case .modbus:
            let open = h.ports.contains { $0.port == 502 && $0.transport == .tcp }
            return open ? "\(s.modbus.table.rawValue) \(s.modbus.start)–\(s.modbus.start + s.modbus.count - 1) · unit \(s.modbus.unit)"
                : String(localized: "沒偵測到 502/tcp，仍可執行")
        case .trace:
            return s.trace.continuous ? String(localized: "持續追蹤 · 每 \(Int(s.trace.interval)) 秒") : String(localized: "只跑一輪")
        case .traffic:
            let open = h.ports.contains { $0.port == 161 && $0.transport == .udp }
            return open ? "\(s.snmp.summary) · " + String(localized: "每 \(Int(s.traffic.interval)) 秒") : String(localized: "沒偵測到 161/udp，仍可執行")
        }
    }
}

/// 工具列右邊的狀態：執行中、完成摘要；還沒跑過時顯示要做什麼
struct ToolStatus: View {
    let state: StepState
    let hint: String

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case .running:
                ProgressView().controlSize(.small)
                Text("執行中…").foregroundStyle(Theme.accent)
            case .progress(let s):
                ProgressView().controlSize(.small)
                Text(s).foregroundStyle(Theme.accent)
            case .done(let s):
                Text("✓ " + s).foregroundStyle(.green)
            case .idle, .failed:
                Text(hint).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.18), value: state)
    }
}

extension View {
    /// 展開中步驟的結果框
    /// 不加外框：原本的 2px 強調色外框看起來像一直被選取或出錯
    func stepFrame() -> some View {
        frame(minHeight: 160, maxHeight: .infinity)
    }

    /// 結果表格：不畫整片假條紋（資料少時看起來像有空列）
    func resultTable() -> some View {
        alternatingRowBackgrounds(.disabled).stepFrame()
    }
}

/// 結果分頁：每頁筆數可選，記在偏好設定裡（SNMP、Modbus 共用）
let pageSizes = [50, 100, 200, 500]

struct PageBar: View {
    @Binding var page: Int
    let total: Int
    @AppStorage("resultsPageSize") private var pageSize = 100

    private var pages: Int { max(1, (total + pageSize - 1) / pageSize) }

    var body: some View {
        HStack(spacing: 10) {
            // 空間夠就寫完整，不夠改短版，再不夠就不顯示；翻頁按鈕保持完整
            ViewThatFits(in: .horizontal) {
                Text(total == 0 ? String(localized: "沒有資料")
                     : String(localized: "第 \(page * pageSize + 1)–\(min(total, (page + 1) * pageSize)) 筆，共 \(total) 筆"))
                Text(total == 0 ? String(localized: "沒有資料") : String(localized: "共 \(total) 筆"))
                Color.clear.frame(width: 0, height: 0)
            }
            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            .lineLimit(1)
            .layoutPriority(-1)
            Spacer(minLength: 4)
            Picker("每頁", selection: $pageSize) {
                ForEach(pageSizes, id: \.self) { Text("\($0) 筆").tag($0) }
            }
            .fixedSize()
            .help("每頁顯示幾筆")
            HStack(spacing: 4) {
                Button("第一頁") { page = 0 }.disabled(page == 0)
                Button { page -= 1 } label: { Image(systemName: "chevron.left") }
                    .help("上一頁").disabled(page == 0)
                Text("\(page + 1) / \(pages) 頁").monospacedDigit().frame(minWidth: 64)
                Button { page += 1 } label: { Image(systemName: "chevron.right") }
                    .help("下一頁").disabled(page >= pages - 1)
                Button("最後一頁") { page = pages - 1 }.disabled(page >= pages - 1)
            }
            .fixedSize()
        }
        .controlSize(.small)
        // 篩選或改每頁筆數後，頁碼不能超出範圍
        .onChange(of: total) { clamp() }
        .onChange(of: pageSize) { clamp() }
    }

    private func clamp() { if page > pages - 1 { page = pages - 1 } }
}

extension Array {
    func page(_ p: Int, size: Int) -> ArraySlice<Element> {
        let start = Swift.min(p * size, count)
        return self[start..<Swift.min(start + size, count)]
    }
}

struct SNMPResults: View {
    let step: SNMPStep
    let search: String
    let ip: String
    @State private var library = MIBLibrary.shared
    @State private var page = 0
    @AppStorage("resultsPageSize") private var pageSize = 100
    @State private var selection: WalkRow.ID?

    var body: some View {
        let mib = library.index
        let q = search.lowercased()
        let shown = q.isEmpty ? step.rows : step.rows.filter {
            "\($0.oid) \(mib.name(for: $0.oid)) \(mib.display($0.value, for: $0.oid))".lowercased().contains(q)
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                PageBar(page: $page, total: shown.count)
                Button("匯出 CSV") {
                    do {
                        try saveCSV(name: "snmpwalk-\(ip).csv",
                                    header: ["OID", String(localized: "名稱"), String(localized: "型別"), String(localized: "值"), String(localized: "說明")],
                                    rows: shown.map { [$0.oid.description, mib.name(for: $0.oid), $0.value.typeName,
                                                       mib.display($0.value, for: $0.oid), mib.description(for: $0.oid) ?? ""] })
                    } catch { step.state = .failed(error.localizedDescription) }
                }
                .disabled(shown.isEmpty)
                .controlSize(.small)
            }
            Table(Array(shown.page(page, size: pageSize)), selection: $selection) {
                TableColumn("名稱") { r in
                    Text(mib.name(for: r.oid)).textSelection(.enabled).help(mib.description(for: r.oid) ?? "")
                }.width(min: 90, ideal: 150)
                TableColumn("OID") { r in Text(r.oid.description).font(Theme.mono(12)).textSelection(.enabled) }.width(min: 90, ideal: 150)
                TableColumn("型別") { r in Text(r.value.typeName) }.width(min: 60, ideal: 80)
                TableColumn("值") { r in Text(mib.display(r.value, for: r.oid)).textSelection(.enabled) }.width(min: 120, ideal: 240)
            }
            .resultTable()
            .onChange(of: search) { page = 0 }
            #if QA
            .onReceive(NotificationCenter.default.publisher(for: QARunner.selectFirstSNMPRow)) { _ in selection = shown.first?.id }
            #endif
            // 選一列時顯示 MIB 裡的說明
            if let id = selection, let row = step.rows.first(where: { $0.id == id }) {
                let desc = mib.description(for: row.oid)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mib.name(for: row.oid)).font(.callout.bold())
                    // 說明可能很長：固定高度、可捲動看完整內容
                    ScrollView {
                        Text(desc ?? String(localized: "沒有說明。匯入定義這個 OID 的 MIB 檔後就會顯示。"))
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 96)
                    .id(id)   // 換一列時捲回最上面
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
        }
    }
}

struct ModbusResults: View {
    @Bindable var step: ModbusStep
    let search: String
    @State private var selection: ModbusFormat.Row.ID?
    @State private var writing = false
    @State private var multiple = false
    @State private var page = 0
    @AppStorage("resultsPageSize") private var pageSize = 100

    private var writable: Bool { step.lastTable == .coils || step.lastTable == .holdingRegisters }

    var body: some View {
        let q = search.lowercased()
        let shown = q.isEmpty ? step.rows : step.rows.filter { "\($0.address) \($0.raw) \($0.value)".lowercased().contains(q) }
        VStack(alignment: .leading, spacing: 6) {
            if let identity = step.identity { Text(identity).font(.callout).foregroundStyle(.secondary) }
            HStack {
                PageBar(page: $page, total: shown.count)
            }
            HStack(alignment: .top, spacing: 12) {
                Table(Array(shown.page(page, size: pageSize)), selection: $selection) {
                    TableColumn("位址") { r in Text(String(r.address)).font(Theme.mono(13, .bold)) }.width(min: 50, ideal: 70)
                    TableColumn("名稱") { r in LabelName(label: step.labels[r.address]) }.width(min: 70, ideal: 110)
                    TableColumn("原始值") { r in Text(r.raw).font(Theme.mono(12)).foregroundStyle(.secondary) }.width(min: 80, ideal: 130)
                    TableColumn("值") { r in
                        Text(step.labels[r.address].flatMap { l in ModbusTrend.number(r).map { l.withUnit(l.format($0)) } } ?? r.value)
                            .textSelection(.enabled)
                    }
                }
                .onChange(of: selection) { if let a = selection { step.labelAddress = a } }
                .contextMenu(forSelectionType: ModbusFormat.Row.ID.self) { ids in
                    if writable, step.policy.canWrite, !step.isPolling, let id = ids.first {
                        Button("寫入這個位址…") { selection = id; writing = true }
                    }
                }
                .resultTable()
                .onChange(of: search) { page = 0 }
                if !step.units.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Unit ID 掃描結果").font(.headline)
                        List(step.units) { u in
                            Button { step.unit = u.unit } label: {
                                HStack {
                                    Text(verbatim: "Unit \(u.unit)").font(Theme.mono(12, .bold))
                                    Spacer()
                                    Text(u.status).foregroundStyle(.secondary)
                                    if u.unit == step.unit { Image(systemName: "checkmark") }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        Text("點一下換成這個 unit").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 200)
                }
            }
            writeBar
        }
        .onChange(of: step.policy.revision) { writing = false; multiple = false }
    }

    private var writeBar: some View {
        let policy = step.policy
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                PolicyLabel(policy: policy).font(.headline)
                Spacer()
                PolicyLogButton(policy: policy)
                TemporaryAccess(policy: policy)
            }
            Text(policy.temporary ? SiteMode.normal.detail : policy.mode.detail)
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if writable {
                    if let selection {
                        Text("位址").foregroundStyle(.secondary)
                        Text(verbatim: String(selection)).monospacedDigit()
                    }
                    Button("寫入所選位址…") { writing = true }
                        .controlSize(.small)
                        .disabled(selection == nil || step.isPolling)
                        .help("先在表格選一列；也可以在那一列按右鍵")
                        .popover(isPresented: $writing, arrowEdge: .bottom) {
                            if let address = selection {
                                RowWriteForm(step: step, address: address) { writing = false }
                            }
                        }
                }
                Button("多筆寫入") { step.writeArmed = false; multiple = true }
                    .popover(isPresented: $multiple) {
                        MultipleWriteForm(mb: step) { multiple = false }
                    }
            }
            .disabled(!policy.canWrite || step.isPolling)
        }
        .controlSize(.small)
        .padding(10)
        .background((policy.mode == .normal ? Color.secondary : Theme.accent).opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MultipleWriteForm: View {
    @Bindable var mb: ModbusStep
    let done: () -> Void

    var body: some View {
        Form {
            Picker("寫入目標", selection: $mb.writeTarget) {
                ForEach(ModbusStep.WriteTarget.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
            }
            TextField("起始位址", value: $mb.writeStart, format: .number.grouping(.never)).formRow("起始位址")
            TextField("值", text: $mb.writeText, prompt: Text(mb.writeTarget == .coils ? LocalizedStringKey("0/1，逗號分隔") : "逗號分隔，可用 0x")).formRow("值")
            Toggle("我了解寫入會直接改變設備狀態", isOn: $mb.writeArmed)
            Button("寫入…", role: .destructive) {
                mb.prepareWrite()
                if mb.pendingWrite != nil { done() }
            }
                .disabled(!mb.policy.canWrite || !mb.writeArmed || mb.writeText.isEmpty || mb.isPolling)
        }
        .padding(16).frame(width: 390)
    }
}

/// 表格列上的「寫入…」：寫入該位址（原始 16 位元值或 coil 0/1），勾選後再由對話框確認
struct RowWriteForm: View {
    let step: ModbusStep
    let address: Int
    let done: () -> Void
    @State private var text = ""
    @State private var armed = false

    private var coils: Bool { step.lastTable == .coils }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(coils ? "寫入 Coil \(String(address))" : "寫入 Holding Register \(String(address))").font(.headline)
            TextField(coils ? LocalizedStringKey("值（0/1，逗號分隔）") : "值（逗號分隔，可用 0x）", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
            // ponytail: 寫的是原始 16 位元值；Float32 等格式要自己換算，有需要再加格式換算
            if !coils { Text("寫入原始 16 位元值；多個值會寫到後面的位址").font(.caption).foregroundStyle(.secondary) }
            Toggle("我了解寫入會直接改變設備狀態", isOn: $armed)
            HStack {
                Spacer()
                Button("取消", role: .cancel, action: done)
                Button("寫入…", role: .destructive) {
                    guard step.policy.canWrite, let ticket = step.policy.gate.ticket else { return }
                    do {
                        step.pendingWrite = .init(target: coils ? .coils : .holding, address: address,
                                                  values: try ModbusFormat.parseValues(text, coils: coils), ticket: ticket)
                        done()
                    } catch { step.state = .failed(error.localizedDescription) }
                }
                .disabled(!armed || text.isEmpty || !step.policy.canWrite)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }
}

// MARK: 右側設定欄

struct StepInspector: View {
    @Bindable var model: AppModel
    let key: String
    @Bindable var session: HostSession
    let ip: String
    @Binding var editingSNMP: Bool

    var body: some View {
        Form {
            switch session.step {
            case .ports: portsForm
            case .snmp: snmpForm
            case .modbus:
                if session.modbus.templatesOpen {
                    Section("點位範本") {
                        Text("從來源選單匯入 CSV，或選取目前設備的標籤。使用分享選單儲存範本或匯出 CSV。")
                        Text("同位址預設保留原設定。請逐筆確認後勾選「改用範本」。")
                        Text("範本不含設備連線資訊。套用不會寫入設備。")
                    }
                } else if let preview = session.modbus.preview {
                    RegisterPreviewInspector(preview: preview, step: session.modbus)
                } else { modbusForm }
            case .trace: TraceForm(step: session.trace, busy: session.busy)
            case .traffic: TrafficForm(step: session.traffic, snmp: session.snmp, busy: session.busy, editingSNMP: $editingSNMP)
            }
        }
        .formStyle(.grouped)
        // 可輸入的欄位要有底色與外框，跟唯讀的數值分得出來
        .textFieldStyle(InputFieldStyle())
    }

    @ViewBuilder private var portsForm: some View {
        Section {
            TextField(text: $session.portsText, prompt: Text("沿用「所有主機」的 Port 設定")) { Text("這台要掃的 port") }
                .labelsHidden()
                .font(.body.monospaced())
        } header: {
            Text("這台要掃的 port")
        } footer: {
            Text("只改這台時才填；留白就用「所有主機」頁上方的 Port 設定。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder private var snmpForm: some View {
        @Bindable var snmp = session.snmp
        Section("SNMP Walk") {
            LabeledContent("起始 OID") {
                HStack {
                    TextField("起始 OID", text: $snmp.rootText).labelsHidden().font(.body.monospaced())
                    Menu("常用") {
                        ForEach(SNMPNames.shortcuts, id: \.oid) { sc in
                            Button("\(sc.name)  (\(sc.oid))") { snmp.rootText = sc.oid }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        Section {
            LabeledContent("版本", value: snmp.summary)
            LabeledContent(String("Port"), value: String(snmp.creds.port))
            Button("編輯連線設定…") { editingSNMP = true }.disabled(session.busy)
        } header: {
            Text("連線設定")
        } footer: {
            Text(snmp.savedInKeychain ? "已存在鑰匙圈，依這台的 MAC 記住" : "Walk 成功後會存進鑰匙圈").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        MIBSection()
    }

    @ViewBuilder private var modbusForm: some View {
        @Bindable var mb = session.modbus
        Section {
            TextField(String("Port"), value: $mb.port, format: .number.grouping(.never)).formRow("Port")
            TextField(String("Unit ID"), value: $mb.unit, format: .number).formRow("Unit ID")
                .help("0～255；直接連 Modbus TCP 裝置常用 1 或 255，閘道器後方的 RTU 裝置用它們各自的位址")
        } header: {
            Text("連線")
        } footer: {
            Text("Port 1～65535；Unit ID 0～255。超出範圍的值不會被接受。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        .disabled(mb.isPolling)
        Section {
            Picker("資料表", selection: $mb.table) {
                Text(verbatim: "Coils (FC 1)").tag(ModbusTable.coils)
                Text(verbatim: "Discrete Inputs (FC 2)").tag(ModbusTable.discreteInputs)
                Text(verbatim: "Holding Registers (FC 3)").tag(ModbusTable.holdingRegisters)
                Text(verbatim: "Input Registers (FC 4)").tag(ModbusTable.inputRegisters)
            }
            TextField("起始位址", value: $mb.start, format: .number.grouping(.never)).formRow("起始位址")
            TextField("數量", value: $mb.count, format: .number.grouping(.never)).formRow("數量")
            Picker("格式", selection: $mb.format) {
                ForEach(ModbusFormat.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
            }
            .disabled(mb.table.isBits)
            Toggle("低位 word 在前（CDAB）", isOn: $mb.wordSwap).disabled(mb.table.isBits || !mb.format.is32Bit)
        } header: {
            Text("讀取")
        } footer: {
            Text("位址 0～65535；數量：暫存器最多 125、coil 最多 2000。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        .disabled(mb.isPolling)
        .onChange(of: mb.format) { mb.reformat() }
        .onChange(of: mb.wordSwap) { mb.reformat() }
        if let a = mb.labelAddress, !mb.lastTable.isBits, !mb.rows.isEmpty {
            LabelEditor(step: mb, address: a).disabled(mb.isPolling)
        }
        Section {
            Toggle("重複讀取並畫趨勢", isOn: $mb.polling).disabled(session.busy || !model.policy.online)
            Picker("間隔", selection: $mb.pollInterval) {
                ForEach([0.25, 0.5, 1, 5], id: \.self) { Text(verbatim: ModbusTrendView.label($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!mb.polling || mb.isPolling)
            Picker("過期門檻", selection: $mb.freshnessCycles) {
                ForEach([2, 3, 5], id: \.self) { n in
                    Text(verbatim: "× \(n) · " + ModbusTrendView.label(Double(n) * (mb.trend?.source?.interval ?? mb.pollInterval))).tag(n)
                }
            }
        } header: {
            Text("輪詢")
        } footer: {
            Text("保留最近 10,000 筆。讀取失敗會記錄事件，過期資料不能保存為驗收結果。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        Section {
            DisclosureGroup("Unit ID 掃描、裝置識別") {
                TextField("範圍", text: $mb.unitRange, prompt: Text(verbatim: "1-247")).formRow("範圍")
                Button("掃描 Unit ID") { session.perform { await mb.scanUnits(ip: ip) } }.disabled(session.busy || !model.policy.online)
                Button("裝置識別") { session.perform { await mb.identify(ip: ip) } }.disabled(session.busy || !model.policy.online)
            }
        }
    }
}

// MARK: Modbus 位址標籤

/// 表格的名稱欄：沒有標籤時提示可以加
struct LabelName: View {
    let label: ModbusLabel?
    var body: some View {
        if let n = label?.name, !n.isEmpty { Text(n) } else { Text("＋ 加標籤").foregroundStyle(.secondary) }
    }
}

extension ModbusLabel {
    func withUnit(_ s: String) -> String { unit.isEmpty ? s : "\(s) \(unit)" }
}

/// 設定欄：編輯表格選取那個位址的標籤
struct LabelEditor: View {
    @Bindable var step: ModbusStep
    let address: Int
    @State private var name = ""
    @State private var scale = ""
    @State private var offset = ""
    @State private var unit = ""
    @State private var error: String?

    private var preview: String {
        guard let raw = step.latestRaw(address) else { return "" }
        let rawText = ModbusTrendView.number(raw)
        guard let l = try? ModbusLabel.parse(name: name, scale: scale, offset: offset, unit: unit) else {
            return String(localized: "原始 \(rawText)（沒有換算）")
        }
        return String(localized: "原始 \(rawText) → \(l.withUnit(l.format(raw)))")
    }

    var body: some View {
        Section {
            TextField("名稱", text: $name, prompt: Text("例如 溫度")).formRow("名稱")
            TextField("倍率", text: $scale, prompt: Text(verbatim: "1")).font(.body.monospaced()).formRow("倍率")
            TextField("偏移", text: $offset, prompt: Text(verbatim: "0")).font(.body.monospaced()).formRow("偏移")
            TextField("單位", text: $unit, prompt: Text("例如 °C")).formRow("單位")
            if let spec = step.labels[address]?.encoding {
                Text(verbatim: spec.type + " · " + spec.order).font(Theme.mono(12))
            }
            Text(verbatim: preview).font(Theme.mono(12)).textSelection(.enabled)
            if let error { Text(error).font(.callout).foregroundStyle(Theme.accent) }
            HStack {
                Spacer()
                Button("清除標籤") {
                    step.setLabel(nil, at: address)
                    load()
                }
                    .disabled(step.labels[address] == nil || step.isPolling)
                Button("套用") { apply() }.buttonStyle(AccentButtonStyle())
            }
        } header: {
            HStack {
                Text("標籤 · 位址 \(String(address))")
                Spacer()
                Text(step.labels[address] == nil ? LocalizedStringKey("還沒有標籤") : "已儲存").foregroundStyle(.secondary)
            }
        } footer: {
            Text("值 ＝ 原始值 × 倍率 ＋ 偏移。標籤記在這台主機的這個 Unit ID 與資料表，下次讀取會自動套用。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        .onChange(of: address, initial: true) { load() }
        .onChange(of: step.labels[address]) { load() }   // 重新讀取或換了 unit 時帶入那一組的標籤
    }

    private func load() {
        let l = step.labels[address]
        name = l?.name ?? ""
        scale = l.map { String($0.scale) } ?? ""
        offset = l.map { $0.offset == 0 ? "" : String($0.offset) } ?? ""
        unit = l?.unit ?? ""
        error = nil
    }

    private func apply() {
        do {
            let label = try ModbusLabel.parse(name: name, scale: scale, offset: offset, unit: unit)
            if label == nil && step.isPolling && step.labels[address]?.encoding != nil {
                error = String(localized: "請先停止目標設備的監看")
                return
            }
            step.setLabel(label, at: address)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: SNMP 連線設定

struct SNMPSettingsSheet: View {
    let step: SNMPStep
    let hostName: String
    let verified: Bool
    let forget: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SNMPCredentials()
    @State private var remember = true
    @State private var confirmForget = false

    /// 設定不完整時說明原因，「完成」不能按
    private var problem: LocalizedStringKey? {
        switch draft.version {
        case .v3:
            if draft.user.isEmpty { return "請填使用者名稱" }
            if draft.auth != nil && draft.authPassword.count < 8 { return "驗證密碼至少 8 個字元" }
            if draft.auth != nil && draft.priv != nil && draft.privPassword.count < 8 { return "加密密碼至少 8 個字元" }
            return nil
        default:
            return draft.community.isEmpty ? "請填 Community" : nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                PageHeading(command: "snmp", title: hostName)
                // 中文說明用系統字；等寬字會把中文字距拉開
                Text("SNMP 連線設定").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
            Form {
                Section {
                    Picker("版本", selection: $draft.version) {
                        ForEach(SNMPVersion.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    TextField(String("Port"), value: $draft.port, format: .number.grouping(.never)).formRow("Port")
                } footer: {
                    Text("Port 1～65535，SNMP 預設 161。").foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                }
                if draft.version == .v3 {
                    Section("使用者與驗證") {
                        TextField("使用者", text: $draft.user).formRow("使用者")
                        Picker("驗證演算法", selection: $draft.auth) {
                            Text("無").tag(SNMPAuthProtocol?.none)
                            ForEach(SNMPAuthProtocol.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(SNMPAuthProtocol?.some($0)) }
                        }
                        SecureField("驗證密碼", text: $draft.authPassword).formRow("驗證密碼").disabled(draft.auth == nil)
                    }
                    Section("加密") {
                        Picker("加密演算法", selection: $draft.priv) {
                            Text("無").tag(SNMPPrivProtocol?.none)
                            ForEach(SNMPPrivProtocol.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(SNMPPrivProtocol?.some($0)) }
                        }
                        .disabled(draft.auth == nil)
                        SecureField("加密密碼", text: $draft.privPassword).formRow("加密密碼").disabled(draft.priv == nil || draft.auth == nil)
                    }
                    Section {
                        DisclosureGroup("進階") {
                            TextField(String("Context"), text: $draft.contextName).formRow("Context")
                        }
                    }
                } else {
                    Section {
                        SecureField(String("Community"), text: $draft.community).formRow("Community")
                    }
                }
                Section {
                    if verified {
                        Toggle("存進鑰匙圈（下次開這台自動帶入）", isOn: $remember)
                    } else {
                        Text("設備身分未確認，暫不讀寫鑰匙圈。")
                    }
                }
            }
            .formStyle(.grouped)
            .textFieldStyle(InputFieldStyle())

            HStack {
                Button("忘記這台的設定", role: .destructive) { confirmForget = true }.disabled(!verified)
                Spacer()
                if let problem { Text(problem).font(.callout).foregroundStyle(Theme.accent) }
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    step.creds = draft
                    step.remember = remember
                    dismiss()
                }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
            .padding(16)
        }
        // 高度跟著內容：v1/v2c 欄位少，v3 多
        .frame(width: 520, height: draft.version == .v3 ? 590 : 400)   // v3 放不下時表單可捲動；不超過最小視窗高度
        .onAppear {
            draft = step.creds
            remember = step.remember
        }
        .alert("要忘記 \(hostName) 的 SNMP 設定嗎？", isPresented: $confirmForget) {
            Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("忘記", role: .destructive) {
                forget()
                dismiss()
            }
        } message: {
            Text("會從鑰匙圈刪除這台的帳號與密碼，之後要重新輸入。")
        }
    }
}
