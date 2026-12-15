import Charts
import ScannerCore
import SwiftUI

// MARK: 介面流量步驟

@Observable @MainActor final class TrafficStep {
    var interval = 5.0
    private(set) var reportIP: String?
    enum Filter { case all, attention, up }
    var filter = Filter.all
    var panel = false
    var byNumber = false
    var ports: [PanelPort] = []
    var savedLayout: PortLayout?
    var draft: PortLayout?
    var firstSlot: String?
    var deviceKey: String?
    var allEvents = false
    var layout: PortLayout { draft ?? savedLayout ?? PortLayout(count: ports.count) }

    func setPanel(_ ports: [PanelPort], key: String?) {
        self.ports = ports
        deviceKey = key
        savedLayout = key.flatMap { PortLayout.load(device: $0) }
        if let savedLayout, !savedLayout.applies(to: ports) { self.savedLayout = nil }
        draft = nil
        firstSlot = nil
        allEvents = false
        panel = !ports.isEmpty
        selected = ports.first?.index
        filter = .all
    }

    func saveLayout(_ value: PortLayout?) {
        if let deviceKey { PortLayout.save(value, device: deviceKey) }
        savedLayout = value
        draft = nil
        firstSlot = nil
    }

    func pick(_ port: PanelPort) {
        selected = port.index
        guard var edit = draft else { return }
        let slot = edit.slot(for: port.id)
        if let firstSlot {
            edit.exchange(firstSlot, slot)
            self.firstSlot = nil
            draft = edit
        } else { firstSlot = slot }
    }

    func status(_ i: NetInterface) -> InterfaceHealth.State {
        if history.health.lastAttempt != history.health.lastSuccess { return .failed }
        return history.health.current[i.index]?.state ?? (i.up ? .up : .unknown)
    }

    func attention(_ i: NetInterface) -> Bool {
        status(i) == .failed || history.health.needsAttention(i.index)
    }

    func matches(_ i: NetInterface) -> Bool {
        switch filter {
        case .all: true
        case .attention: attention(i)
        case .up: status(i) == .up
        }
    }

    func stateText(_ i: NetInterface) -> String {
        switch status(i) {
        case .disabled: return String(localized: "管理停用")
        case .down: return String(localized: "中斷")
        case .failed: return String(localized: "讀取失敗")
        case .unknown: return String(localized: "未知")
        case .up:
            if let p = history.latest(i.index), p.inBps == 0 && p.outBps == 0 { return String(localized: "無流量") }
            return String(localized: "上線")
        }
    }

    // 取消監看時，背景工作在目前的阻塞式請求結束後就停止，不再取下一批。
    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(operation: work)
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    var bytes = false                 // 單位：false = bps，true = Bytes/s
    var selected: UInt32?
    var state = StepState.idle
    private(set) var interfaces: [NetInterface] = []
    private(set) var history = TrafficHistory()
    private(set) var isMonitoring = false

    static let span: TimeInterval = 300

    /// 先讀介面清單，再每隔 interval 讀一次計數器，直到被停止
    func run(ip: String, creds: SNMPCredentials, deviceKey: String?) async {
        guard let host = IPv4.parse(ip) else { state = .failed(String(localized: "主機必須是 IPv4 位址")); return }
        let started = Date()
        reportIP = nil
        isMonitoring = true
        defer { isMonitoring = false }
        state = .progress(String(localized: "讀取介面清單…"))
        do {
            let (client, list, mapping) = try await background {
                let c = try SNMPClient(host: host, credentials: creds)
                let list = try Traffic.loadInterfaces(c)
                return (c, list, try PanelPort.load(c, interfaces: list))
            }
            try Task.checkCancellation()
            setPanel(mapping, key: deviceKey)
            guard !list.isEmpty else { state = .failed(String(localized: "這台設備沒有回應介面清單（IF-MIB）")); return }
            interfaces = list
            history = TrafficHistory()
            let probe = list.first { $0.up }?.index ?? list[0].index
            let version = creds.version
            let wide = try await background { Traffic.supportsWide(client, version: version, index: probe) }
            let indexes = list.map(\.index)
            state = .running
            while !Task.isCancelled {
                let t = Date()
                let reading = try? await background { try Traffic.sample(client, indexes: indexes, wide: wide) }
                if Task.isCancelled { break }
                history.record(reading)
                reportIP = ip
                if selected == nil || !interfaces.contains(where: { $0.index == selected }), let busiest = sorted().first {
                    selected = busiest.index
                }
                let left = interval - Date().timeIntervalSince(t)
                if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            }
            state = .done(String(localized: "已停止監看 · 共 \(history.reads) 次 · 讀取失敗 \(history.failures) 次 · \(elapsed(since: started))"))
        } catch is CancellationError {
            state = .done(String(localized: "已停止"))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// 依目前流量排序；啟用中的在前
    func sorted() -> [NetInterface] {
        let shown = interfaces.filter(matches)
        return shown.sorted { a, b in
            if byNumber { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            if (status(a) == .up) != (status(b) == .up) { return status(a) == .up }
            return total(a.index) > total(b.index)
        }
    }

    func total(_ index: UInt32) -> Double {
        history.latest(index).map { ($0.inBps ?? 0) + ($0.outBps ?? 0) } ?? 0
    }

    func text(_ bps: Double?) -> String { bps.map { Traffic.format($0, bytes: bytes) } ?? "—" }

    /// QA 截圖用：直接放進介面清單與示範資料
    func loadDemo(_ list: [NetInterface], readings: [Traffic.Reading]) {
        interfaces = list
        history = TrafficHistory()
        readings.forEach { history.record($0) }
        setPanel(PanelPort.resolve(list), key: nil)
        panel = false
        selected = list.first { $0.name == "Gi1/0/24" }?.index
        state = .done(String(localized: "已停止監看 · 共 \(history.reads) 次 · 讀取失敗 \(history.failures) 次 · 5:00"))
    }
}

// MARK: 結果

struct TrafficResults: View {
    @Bindable var step: TrafficStep

    private struct Row: Identifiable {
        let i: NetInterface
        let now: TrafficHistory.Point?
        let use: Double?
        let peakUse: Double?
        let series: [TrafficHistory.Point]
        var id: UInt32 { i.index }
    }

    var body: some View {
        if step.interfaces.isEmpty {
            Text(step.isMonitoring ? LocalizedStringKey("讀取介面清單…") : "按「開始監看」會先讀這台的介面清單，再每隔幾秒讀一次各介面的流量計數器。連線設定跟 SNMP 工具共用。")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
        }
    }

    private var content: some View {
        let now = step.history.health.lastAttempt ?? Date()
        let since = now.addingTimeInterval(-TrafficStep.span)
        let mapped = Set(step.ports.map(\.index))
        let list = step.sorted().filter { !step.panel || mapped.contains($0.index) }
        let rows = list.map { i -> Row in
            let p = step.history.latest(i.index)
            let speed = i.speedMbps.map { $0 * 1_000_000 }
            let use = speed.flatMap { s in [p?.inBps, p?.outBps].compactMap { $0 }.max().map { $0 / s } }
            let peak = speed.flatMap { s in step.history.peak(i.index, since: since).map { $0 / s } }
            return Row(i: i, now: p, use: use, peakUse: peak, series: step.history.series(i.index, since: since))
        }
        let busiest = rows.compactMap { r in r.peakUse.map { (r, $0) } }.max { $0.1 < $1.1 }
        let sel = rows.first { $0.id == step.selected } ?? rows.first
        let counted = step.interfaces.filter { !step.panel || mapped.contains($0.index) }
        let health = step.history.health
        let rates = counted.compactMap { step.history.latest($0.index) }
        let incoming = rates.compactMap(\.inBps)
        let outgoing = rates.compactMap(\.outBps)
        return VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                if let (r, peak) = busiest {
                    HStack(alignment: .top, spacing: 16) {
                        statusStats(counted)
                        rateStats(incoming, outgoing)
                        healthStats(counted)
                        stat(Self.pct(peak), LocalizedStringKey("最高使用率 · \(r.i.name)"), attention: peak >= 0.8)
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    statusStats(counted)
                    rateStats(incoming, outgoing)
                    healthStats(counted)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 16) { statusStats(counted); healthStats(counted) }
                    HStack(spacing: 16) { rateStats(incoming, outgoing) }
                }
            }
            if step.isMonitoring && step.history.reads < 2 {
                Text("第一個速率要等第二次讀取才算得出來，約 \(Int(step.interval)) 秒後就有數字。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Picker("顯示方式", selection: $step.panel) {
                    Text("埠位面板").tag(true)
                    Text("表格").tag(false)
                }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(step.ports.isEmpty)
                Spacer()
                Picker("過濾", selection: $step.filter) {
                    Text("全部").tag(TrafficStep.Filter.all)
                    Text("需注意").tag(TrafficStep.Filter.attention)
                    Text("上線").tag(TrafficStep.Filter.up)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.disabled(step.draft != nil)
            if step.panel {
                ScrollView {
                    PortPanelView(step: step, selected: sel?.id)
                    if let sel { detail(sel, now: now) }
                    InterfaceEventsView(step: step, selected: sel?.id)
                }
            } else {
                GeometryReader { space in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let sel { detail(sel, now: now) }
                            interfaceTable(rows, selected: sel?.id, now: now)
                            InterfaceEventsView(step: step, selected: sel?.id)
                        }
                        .frame(height: max(380, space.size.height))
                    }
                }
            }
            HStack {
                Text("最近 5 分鐘 · 僅含有效增量，— 表示資料不足")
                Spacer()
                if let date = health.lastSuccess {
                    Text("最後讀取 \(date.formatted(date: .omitted, time: .standard))")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: sel?.id, initial: true) { step.selected = sel?.id }
    }

    @ViewBuilder private func statusStats(_ counted: [NetInterface]) -> some View {
        stat("\(counted.filter { step.status($0) == .up }.count)", "上線介面", unit: "/\(counted.count)")
        stat("\(counted.filter(step.attention).count)", "需注意", attention: counted.contains(where: step.attention))
    }

    @ViewBuilder private func rateStats(_ incoming: [Double], _ outgoing: [Double]) -> some View {
        stat(step.text(incoming.isEmpty ? nil : incoming.reduce(0, +)), "全部進來")
        stat(step.text(outgoing.isEmpty ? nil : outgoing.reduce(0, +)), "全部出去")
    }

    @ViewBuilder private func healthStats(_ counted: [NetInterface]) -> some View {
        stat(total(counted, .inErrors, .outErrors), "收發錯誤")
        stat(total(counted, .inDiscards, .outDiscards), "丟棄封包")
    }

    private func total(_ list: [NetInterface], _ x: InterfaceMetric, _ y: InterfaceMetric) -> String {
        let counts = list.compactMap { step.history.health.sum($0.index, x, y) }
        return counts.isEmpty ? "—" : String(counts.reduce(0, +))
    }

    private func interfaceTable(_ rows: [Row], selected: UInt32?, now: Date) -> some View {
        Table(rows, selection: $step.selected) {
            TableColumn("介面") { r in
                Text(verbatim: r.i.name).font(Theme.mono(13, .bold)).foregroundStyle(step.attention(r.i) ? Theme.accent : .primary)
            }
            .width(min: 64, ideal: 76, max: 100)
            TableColumn("說明 · 速率") { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: r.i.alias.isEmpty ? "—" : r.i.alias).font(.caption)
                        .foregroundStyle(r.i.alias.isEmpty ? .secondary : .primary)
                    Text(verbatim: Self.speed(r.i.speedMbps) + " · " + step.stateText(r.i)).font(Theme.mono(11)).foregroundStyle(.secondary)
                }
            }
            .width(min: 80, ideal: 100, max: 130)
            TableColumn("進") { r in Text(step.text(r.now?.inBps)).font(Theme.mono(12, .bold)) }
                .width(min: 62, ideal: 70, max: 80)
            TableColumn("出") { r in Text(step.text(r.now?.outBps)).font(Theme.mono(12)) }
                .width(min: 62, ideal: 70, max: 80)
            TableColumn("使用率 · 最高") { r in
                HStack(spacing: 6) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                            RoundedRectangle(cornerRadius: 2).fill((r.use ?? 0) >= 0.8 ? Theme.accent : Color.secondary.opacity(0.6))
                                .frame(width: g.size.width * min(1, r.use ?? 0))
                        }
                    }
                    .frame(width: 40, height: 8)
                    Text(verbatim: "\(Self.pct(r.use)) · \(Self.pct(r.peakUse))").font(Theme.mono(11))
                        .foregroundStyle((r.peakUse ?? 0) >= 0.8 ? Theme.accent : .secondary)
                }
            }
            .width(min: 110, ideal: 124, max: 140)
            TableColumn("錯誤") { r in Text(verbatim: step.history.health.sum(r.id, .inErrors, .outErrors).map(String.init) ?? "—") }.width(46)
            TableColumn("丟棄") { r in Text(verbatim: step.history.health.sum(r.id, .inDiscards, .outDiscards).map(String.init) ?? "—") }.width(46)
            TableColumn("趨勢") { r in sparkline(r, selected: r.id == selected, now: now) }
                .width(min: 50, ideal: 70)
        }
        // 更換設備介面清單時，舊表格的選取列可能已對應到不同的介面。
        .id(step.interfaces.map(\.index))
        .alternatingRowBackgrounds(.disabled)
        .frame(minHeight: 88)
    }

    private func detail(_ r: Row, now: Date) -> some View {
        let peak = r.series.flatMap { [$0.inBps, $0.outBps] }.compactMap { $0 }.max() ?? 0
        let limit = r.i.speedMbps.map { $0 * 1_000_000 * 0.8 }
        // 接近 80% 線時把它畫進來；流量很小時不為了它把線壓扁
        let top = max(peak * 1.15, limit.map { $0 <= peak * 1.6 ? $0 * 1.06 : 0 } ?? 0, 1)
        let showLimit = limit.map { $0 <= top } ?? false
        let k = step.bytes ? 1.0 / 8 : 1
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "\(r.i.name) · \(r.i.alias.isEmpty ? "—" : r.i.alias) · \(Self.speed(r.i.speedMbps))").font(.callout.weight(.semibold))
                Spacer()
                legend(String(localized: "進"), step.text(r.now?.inBps), dashed: false)
                legend(String(localized: "出"), step.text(r.now?.outBps), dashed: true)
            }
            Chart {
                if showLimit, let limit {
                    RuleMark(y: .value("速率", limit * k))
                        .foregroundStyle(Theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text(verbatim: "80% · \(step.text(limit))").font(Theme.mono(10)).foregroundStyle(Theme.accent)
                        }
                }
                ForEach(r.series, id: \.t) { p in
                    if let v = p.outBps {
                        LineMark(x: .value("時間", p.t), y: .value("速率", v * k), series: .value("方向", "out"))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                    if let v = p.inBps {
                        LineMark(x: .value("時間", p.t), y: .value("速率", v * k), series: .value("方向", "in"))
                            .foregroundStyle(Color.primary)
                            .lineStyle(StrokeStyle(lineWidth: 1.75, lineJoin: .round))
                    }
                }
            }
            .chartXScale(domain: now.addingTimeInterval(-TrafficStep.span)...now)
            .chartYScale(domain: 0...(top * k))
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute()).font(Theme.mono(10))
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let d = v.as(Double.self) { Text(verbatim: Traffic.format(d / k, bytes: step.bytes)).font(Theme.mono(10)) } }
                }
            }
            .frame(height: step.panel ? 108 : 80)
            .accessibilityLabel("\(r.i.name) 最近 5 分鐘的進出流量")
        }
    }

    private func legend(_ label: String, _ value: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Rectangle().fill(dashed ? Color.secondary : Color.primary).frame(width: 14, height: dashed ? 1.5 : 2)
            Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(Theme.mono(12, .bold))
        }
    }

    private func sparkline(_ r: Row, selected: Bool, now: Date) -> some View {
        let top = max(r.series.compactMap(\.inBps).max() ?? 1, 1)
        return Chart(r.series, id: \.t) { p in
            if let v = p.inBps {
                LineMark(x: .value("時間", p.t), y: .value("速率", v))
                    .foregroundStyle(selected ? Theme.accent : .secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1.25))
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-TrafficStep.span)...now)
        .chartYScale(domain: 0...(top * 1.05))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    private func stat(_ value: String, _ label: LocalizedStringKey, unit: String? = nil, attention: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(verbatim: value).font(Theme.mono(26, .bold)).foregroundStyle(attention ? Theme.accent : .primary)
                if let unit { Text(verbatim: unit).font(Theme.mono(15, .bold)).foregroundStyle(.secondary) }
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    static func speed(_ mbps: Double?) -> String {
        guard let mbps else { return "—" }
        return mbps >= 1000 ? "\((mbps / 1000).formatted(.number.precision(.fractionLength(0...1)))) Gbps" : "\(Int(mbps)) Mbps"
    }

    static func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }
}

// MARK: 設定欄

struct TrafficForm: View {
    @Bindable var step: TrafficStep
    let snmp: SNMPStep
    let busy: Bool
    @Binding var editingSNMP: Bool

    var body: some View {
        Section {
            Picker("間隔", selection: $step.interval) {
                ForEach([2.0, 5, 10, 30], id: \.self) { Text(verbatim: "\(Int($0))s").tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(busy)
            Toggle("依介面名稱排序", isOn: $step.byNumber).disabled(step.panel)
            Picker("單位", selection: $step.bytes) {
                Text(verbatim: "bps").tag(false)
                Text(verbatim: "Bytes/s").tag(true)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("流量")
        } footer: {
            Text("讀 ifHCInOctets／ifHCOutOctets（64 位元），兩次讀取相減換算成速率。只支援 v1 的設備改用 32 位元計數器，並處理計數器歸零。每個介面保留最近 1 小時。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        PortPanelSettings(step: step)
        Section {
            LabeledContent("版本", value: snmp.summary)
            LabeledContent(String("Port"), value: String(snmp.creds.port))
            Button("編輯連線設定…") { editingSNMP = true }.disabled(busy)
        } header: {
            Text("連線設定")
        } footer: {
            Text("跟 SNMP 工具共用同一組設定。").foregroundStyle(.secondary)
        }
    }
}
