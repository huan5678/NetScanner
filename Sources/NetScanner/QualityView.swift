import Charts
import ScannerCore
import SwiftUI

/// 連線品質：持續 ping 多台主機，保留最近 30 分鐘的延遲
@Observable @MainActor final class QualityModel {
    static let keep: TimeInterval = 1800   // 每台保留 30 分鐘
    static let span: TimeInterval = 300    // 圖表與統計看最近 5 分鐘

    var targets: [UInt32] = []
    var samples: [UInt32: [PingSample]] = [:]
    var interval: Double = 1 { didSet { monitor?.set(interval: interval) } }
    var paused = false
    var selected: UInt32?
    var now = Date()
    /// 第一次打開時用我的最愛當預設；之後使用者移除光了也不會自己補回來
    private var seeded = false
    @ObservationIgnored private var monitor: PingMonitor?
    /// QA 截圖用：放進示範資料後不要真的 ping
    @ObservationIgnored private var frozen = false

    func loadDemo(_ data: [UInt32: [PingSample]], now: Date) {
        frozen = true; seeded = true
        monitor?.stop()
        targets = data.keys.sorted(); samples = data; self.now = now
    }

    func open(defaults: [UInt32]) {
        if !seeded { seeded = true; if targets.isEmpty { targets = defaults } }
        start()
    }

    func add(_ ip: UInt32) {
        seeded = true
        if !targets.contains(ip) { targets.append(ip) }
        selected = ip
        start()
    }

    func remove(_ ip: UInt32) {
        targets.removeAll { $0 == ip }
        samples[ip] = nil
        if selected == ip { selected = nil }
        monitor?.set(targets: targets)
    }

    func stopMonitoring() {
        paused = true
        monitor?.stop()
        monitor = nil
        targets.removeAll()
        samples.removeAll()
    }

    func togglePause() {
        paused.toggle()
        if paused { monitor?.stop() } else { monitor?.start() }
    }

    private func start() {
        guard !frozen else { return }
        if monitor == nil {
            monitor = PingMonitor(interval: interval) { [weak self] ip, s in
                Task { @MainActor [weak self] in self?.record(ip, s) }
            }
        }
        monitor?.set(targets: targets)
        if !paused { monitor?.start() }
    }

    func record(_ ip: UInt32, _ s: PingSample) {
        guard targets.contains(ip) else { return }
        var list = samples[ip, default: []]
        list.append(s)
        // ponytail: 依時間丟掉 30 分鐘前的資料；陣列 removeFirst 在幾千筆內夠快
        if let i = list.firstIndex(where: { s.t.timeIntervalSince($0.t) <= Self.keep }), i > 0 { list.removeFirst(i) }
        samples[ip] = list
        now = max(now, s.t)
    }

    func window(_ ip: UInt32) -> [PingSample] {
        (samples[ip] ?? []).filter { now.timeIntervalSince($0.t) <= Self.span }
    }

    func health(_ ip: UInt32) -> PingHealth { PingHealth.of(window(ip), now: now) }
    var problemCount: Int { targets.filter { health($0) != .ok }.count }
}

struct QualityView: View {
    @Bindable var model: QualityModel
    @Bindable var app: AppModel
    let search: String
    let openHost: (String) -> Void
    let showAll: () -> Void
    @State private var hover: Date?

    private func name(_ ip: UInt32) -> String {
        let host = app.hosts[ip] ?? app.favorites.values.first { $0.ipValue == ip }
        return host.map { app.displayName($0) } ?? IPv4.string(ip)
    }
    private func tail(_ ip: UInt32) -> String { "." + String(ip & 255) }
    private func ms(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v < 10 ? String(format: "%.1f ms", v) : String(format: "%.0f ms", v)
    }
    private func pct(_ r: Double) -> String { String(format: "%.1f%%", r * 100) }

    private struct Row: Identifiable {
        let id: UInt32
        let name: String
        let stats: PingStats
        let health: PingHealth
        let window: [PingSample]
    }

    private var rows: [Row] {
        let q = search.lowercased()
        return model.targets.map { ip in
            let w = model.window(ip)
            return Row(id: ip, name: name(ip), stats: PingStats(w.map(\.rtt)), health: PingHealth.of(w, now: model.now), window: w)
        }
        .filter { q.isEmpty || "\($0.name) \(IPv4.string($0.id))".lowercased().contains(q) }
    }

    var body: some View {
        Group {
            if model.targets.isEmpty { emptyState } else { page }
        }
        .task { model.open(defaults: app.favorites.values.map(\.ipValue).sorted()) }
    }

    // MARK: 頁面

    private var page: some View {
        let rows = rows
        let selected = rows.first { $0.id == model.selected } ?? rows.first { $0.health != .ok } ?? rows.first
        // 整頁可以捲動：圖表、表格、詳細圖加起來比小視窗高
        return ScrollView { VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                PageHeading(command: "ping", title: String(localized: "\(model.targets.count) 台 · 每 \(Int(model.interval)) 秒")) {
                    Picker("取樣間隔", selection: $model.interval) {
                        Text("1 秒").tag(1.0)
                        Text("2 秒").tag(2.0)
                        Text("5 秒").tag(5.0)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Button("匯出 CSV") { exportCSV() }
                    Button(model.paused ? LocalizedStringKey("繼續") : "暫停") { model.togglePause() }
                        .buttonStyle(AccentButtonStyle())
                }
                Text("預設監測我的最愛；在「所有主機」的指令列打 ping .40 再加一台。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 36) {
                BigStat(value: "\(rows.filter { $0.health == .ok }.count)", label: "台正常")
                let warn = rows.filter { $0.health == .warn }.count, down = rows.filter { $0.health == .down }.count
                BigStat(value: "\(warn)", label: "台不穩", attention: warn > 0)
                BigStat(value: "\(down)", label: "台斷線", attention: down > 0)
                let all = rows.map(\.stats.lossRate)
                BigStat(value: pct(all.isEmpty ? 0 : all.reduce(0, +) / Double(all.count)), label: "整體掉封包")
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("延遲比較 · 最近 5 分鐘（ms）")
                    Spacer()
                    Text("灰線正常 · 橙線有問題 · 黑線是目前選取的主機")
                }
                .font(.caption).foregroundStyle(.secondary)
                overlay(rows, selected: selected?.id).frame(height: 170)
            }

            // 表格放在捲動頁裡不會自己長高，依列數給高度（表頭約 32、每列約 36）
            table(rows)
                .frame(height: CGFloat(32 + 36 * max(rows.count, 1)))

            if let selected { detail(selected) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14) }
    }

    // MARK: 延遲比較圖

    private struct Point: Identifiable { let id: Int; let t: Date; let v: Double; let series: String }

    /// 掉封包的地方斷開線：每遇到一次掉封包就換一個 series
    private func points(_ ip: UInt32, _ w: [PingSample], cap: Double) -> [Point] {
        var seg = 0, out: [Point] = []
        for (i, s) in w.enumerated() {
            guard let r = s.rtt else { seg += 1; continue }
            out.append(Point(id: i, t: s.t, v: min(r, cap), series: "\(ip)-\(seg)"))
        }
        return out
    }

    private func lineColor(_ r: Row, selected: UInt32?) -> Color {
        r.health != .ok ? Theme.accent : r.id == selected ? .primary : .secondary.opacity(0.45)
    }

    private func overlay(_ rows: [Row], selected: UInt32?) -> some View {
        // 有問題的畫在最上面
        let ordered = rows.sorted { ($0.health != .ok ? 2 : $0.id == selected ? 1 : 0) < ($1.health != .ok ? 2 : $1.id == selected ? 1 : 0) }
        return Chart {
            ForEach(ordered) { r in
                let color = lineColor(r, selected: selected)
                let width: CGFloat = r.health != .ok || r.id == selected ? 2 : 1.25
                ForEach(points(r.id, r.window, cap: 150)) { p in
                    LineMark(x: .value("時間", p.t), y: .value("ms", p.v), series: .value("主機", p.series))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: width, lineJoin: .round))
                }
            }
            if let hover {
                RuleMark(x: .value("時間", hover))
                    .foregroundStyle(.primary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .leading, alignment: .top, spacing: 8) { tooltip(rows, at: hover) }
            }
        }
        .chartXScale(domain: model.now.addingTimeInterval(-QualityModel.span)...model.now)
        .chartYScale(domain: 0...150)
        .chartXAxis {
            AxisMarks(values: .stride(by: .minute)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute()).font(Theme.mono(10))
            }
        }
        .chartYAxis {
            AxisMarks(values: [0, 50, 100, 150]) { _ in
                AxisGridLine()
                AxisValueLabel().font(Theme.mono(10))
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            guard let frame = proxy.plotFrame else { return }
                            hover = proxy.value(atX: loc.x - geo[frame].origin.x, as: Date.self)
                        case .ended:
                            hover = nil
                        }
                    }
            }
        }
        .accessibilityLabel("各主機最近 5 分鐘的延遲折線")
    }

    private func tooltip(_ rows: [Row], at t: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t, format: .dateTime.hour().minute().second()).font(Theme.mono(11)).foregroundStyle(.secondary)
            ForEach(rows) { r in
                // 找最接近的取樣；離太遠（超過 1.5 個間隔）就當沒有資料
                let s = r.window.min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }
                let near = s.flatMap { abs($0.t.timeIntervalSince(t)) <= model.interval * 1.5 ? $0 : nil }
                HStack {
                    Text(r.name).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(near.map { ms($0.rtt) } ?? "—").font(Theme.mono(12))
                        .foregroundStyle(near != nil && near?.rtt == nil ? Theme.accent : .primary)
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(width: 190)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    // MARK: 每台一列

    private func table(_ rows: [Row]) -> some View {
        Table(rows, selection: $model.selected) {
            TableColumn("位址") { r in
                Text(verbatim: tail(r.id)).font(Theme.mono(17, .bold))
                    .foregroundStyle(r.health != .ok ? Theme.accent : .primary)
            }
            .width(min: 40, ideal: 48)
            TableColumn("名稱") { r in Text(r.name).lineLimit(1) }
                .width(min: 60, ideal: 80)
            TableColumn("延遲 · 5 分鐘") { r in sparkline(r) }
                .width(min: 80, ideal: 100)
            TableColumn("時間色帶 · 每格 5 秒") { r in band(r) }
                .width(min: 100, ideal: 130)
            TableColumn("平均") { r in Text(ms(r.stats.avg)).font(Theme.mono(12)) }
                .width(min: 48, ideal: 56)
            TableColumn("抖動") { r in Text(ms(r.stats.jitter)).font(Theme.mono(12)) }
                .width(min: 48, ideal: 56)
            TableColumn("掉封包") { r in
                Text(pct(r.stats.lossRate)).font(Theme.mono(12))
                    .foregroundStyle(r.stats.lossRate > 0.01 ? Theme.accent : .primary)
            }
            .width(min: 44, ideal: 50)
            TableColumn("狀態") { r in
                Text(r.health == .ok ? LocalizedStringKey("正常") : r.health == .warn ? "不穩" : "斷線")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(r.health == .ok ? Color.green : Theme.accent)
            }
            .width(min: 36, ideal: 40)
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollDisabled(true)   // 整頁會捲，表格本身不要再有捲軸；所以欄寬總和要放得進最小視窗（1000 寬）
        .contextMenu(forSelectionType: UInt32.self) { ids in
            if let ip = ids.first {
                Button("開啟主機頁") { openHost((app.hosts[ip]?.favoriteKey) ?? (try? app.openManualHost(IPv4.string(ip))) ?? "ip:\(IPv4.string(ip))") }
                Button("停止監測這台") { model.remove(ip) }
            }
        }
    }

    private func sparkline(_ r: Row) -> some View {
        let top = max(10, r.stats.max ?? 10)
        return Chart(points(r.id, r.window, cap: top)) { p in
            LineMark(x: .value("時間", p.t), y: .value("ms", p.v), series: .value("段", p.series))
                .foregroundStyle(r.health != .ok ? Theme.accent : .secondary)
                .lineStyle(StrokeStyle(lineWidth: 1.25))
        }
        .chartXScale(domain: model.now.addingTimeInterval(-QualityModel.span)...model.now)
        .chartYScale(domain: 0...top)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 24)
        .accessibilityHidden(true)
    }

    private func band(_ r: Row) -> some View {
        let cells = PingBand.cells(r.window, now: model.now)
        return Canvas { ctx, size in
            let w = size.width / CGFloat(cells.count)
            for (i, c) in cells.enumerated() {
                let color: Color = switch c {
                case .empty: .clear
                case .ok: .gray.opacity(0.35)
                case .warn: Theme.accent.opacity(0.4)
                case .loss: Theme.accent
                }
                ctx.fill(Path(CGRect(x: CGFloat(i) * w, y: 0, width: max(1, w - 1), height: size.height)), with: .color(color))
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    // MARK: 選取主機的詳細資料

    private func detail(_ r: Row) -> some View {
        let top = max(10, ((r.stats.max ?? 10) / 10).rounded(.up) * 10)
        return VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(.primary).frame(height: 2)
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text(verbatim: tail(r.id)).font(Theme.mono(28, .bold))
                    .foregroundStyle(r.health != .ok ? Theme.accent : .primary)
                Text(r.name).font(.headline)
                Text(verbatim: IPv4.string(r.id)).font(Theme.mono(12)).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                ForEach([("最低", ms(r.stats.min)), ("平均", ms(r.stats.avg)), ("最高", ms(r.stats.max)), ("抖動", ms(r.stats.jitter))], id: \.0) { label, value in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: value).font(Theme.mono(20, .bold))
                        Text(LocalizedStringKey(label)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: pct(r.stats.lossRate)).font(Theme.mono(20, .bold))
                        .foregroundStyle(r.stats.lossRate > 0.01 ? Theme.accent : .primary)
                    Text("掉封包").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Chart {
                ForEach(points(r.id, r.window, cap: top)) { p in
                    LineMark(x: .value("時間", p.t), y: .value("ms", p.v), series: .value("段", p.series))
                        .foregroundStyle(r.health != .ok ? Theme.accent : .primary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
                ForEach(Array(r.window.enumerated()).filter { $0.element.rtt == nil }, id: \.offset) { _, s in
                    RuleMark(x: .value("時間", s.t), yStart: .value("ms", 0), yEnd: .value("ms", top * 0.1))
                        .foregroundStyle(Theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartXScale(domain: model.now.addingTimeInterval(-QualityModel.span)...model.now)
            .chartYScale(domain: 0...top)
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute()).font(Theme.mono(10))
                }
            }
            .chartYAxis { AxisMarks(values: [0, top / 2, top]) { _ in AxisGridLine(); AxisValueLabel().font(Theme.mono(10)) } }
            .frame(height: 110)
            .accessibilityLabel("\(r.name) 最近 5 分鐘的延遲")
            Text("橙色短線＝那一次沒有回應。點表格裡的一列可以換一台。").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: 沒有主機

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "ping", title: String(localized: "0 台")) { EmptyView() }
            Text("還沒有要監測的主機").font(Theme.mono(20, .bold)).padding(.top, 14)
            Text("連線品質會持續 ping 你選的主機，畫出延遲曲線和掉封包的時間點。預設監測我的最愛；也可以在「所有主機」的指令列打 ping .20 加一台。")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 600, alignment: .leading)
            HStack(spacing: 10) {
                if app.favorites.isEmpty {
                    Button("先掃描網段") { showAll() }.buttonStyle(AccentButtonStyle())
                } else {
                    Button("監測我的最愛（\(app.favorites.count) 台）") {
                        app.favorites.values.map(\.ipValue).sorted().forEach(model.add)
                        model.selected = nil
                    }
                    .buttonStyle(AccentButtonStyle())
                }
            }
            .padding(.top, 4)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func exportCSV() {
        let f = ISO8601DateFormatter()
        let rows = model.targets.flatMap { ip in
            (model.samples[ip] ?? []).map { [f.string(from: $0.t), IPv4.string(ip), name(ip), $0.rtt.map { String(format: "%.2f", $0) } ?? ""] }
        }
        do {
            try saveCSV(name: "ping.csv", header: String(localized: "時間,IP,名稱,延遲 (ms)").components(separatedBy: ","), rows: rows)
        } catch { app.error = error.localizedDescription }
    }
}
