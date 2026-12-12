import Charts
import ScannerCore
import SwiftUI

// MARK: Traceroute 步驟

@Observable @MainActor final class TraceStep {
    var continuous = true            // 關掉就只跑一輪
    var interval = 5.0
    var wait = 1                     // 每一跳等幾秒
    var maxHops = 30
    var resolveNames = true
    var selectedHop: Int?
    var state = StepState.idle
    private(set) var history = TraceHistory()
    private(set) var names: [String: String] = [:]   // 反查結果；空字串 = 查過但沒有名稱
    private(set) var rounds = 0
    private(set) var isTracing = false
    private(set) var target = ""

    func run(ip: String) async {
        let started = Date()
        history = TraceHistory()
        rounds = 0
        target = ip
        isTracing = true
        defer { isTracing = false }
        state = .running
        repeat {
            let t = Date()
            let hops = await Traceroute.run(target: ip, wait: wait, maxHops: maxHops)
            if Task.isCancelled { break }
            guard !hops.isEmpty else {
                state = .failed(String(localized: "traceroute 沒有結果，請確認位址是否正確"))
                return
            }
            history.record(hops)
            rounds += 1
            if selectedHop == nil || !hops.contains(where: { $0.n == selectedHop }) {
                selectedHop = TraceHistory.slowHop(history.stats()) ?? hops.last?.n
            }
            if resolveNames { resolve(hops.compactMap(\.ip)) }
            if !continuous { break }
            let left = interval - Date().timeIntervalSince(t)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
        } while !Task.isCancelled
        state = .done(String(localized: "共 \(rounds) 輪 · \(elapsed(since: started))"))
    }

    /// 反查名稱各自在背景查，不擋住下一輪
    private func resolve(_ ips: [String]) {
        for ip in Set(ips) where names[ip] == nil {
            names[ip] = ""
            guard let v = IPv4.parse(ip) else { continue }
            Task { if let n = await NetScan.hostName(v) { names[ip] = n } }
        }
    }

    var reachedTarget: Bool { history.rounds.last?.last?.ip == target }

    /// QA 截圖用：直接放進一段示範資料
    func loadDemo(_ rounds: [[Traceroute.Hop]], target: String) {
        history = TraceHistory()
        rounds.forEach { history.record($0) }
        self.rounds = rounds.count
        self.target = target
        selectedHop = TraceHistory.slowHop(history.stats())
        state = .done(String(localized: "共 \(rounds.count) 輪 · 3:00"))
    }
}

// MARK: 結果

struct TraceResults: View {
    @Bindable var step: TraceStep

    private struct Row: Identifiable {
        let s: TraceHistory.HopStats
        let delta: Double?            // 比前一個有回應的跳多幾 ms
        let jump: Bool
        var id: Int { s.n }
    }

    var body: some View {
        let stats = step.history.stats()
        if stats.isEmpty {
            Text(step.isTracing ? LocalizedStringKey("第一輪追蹤中…") : "按「開始追蹤」看封包經過哪幾跳、慢在哪一跳。關掉右側「持續追蹤」就只跑一輪。")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content(stats)
        }
    }

    private func content(_ stats: [TraceHistory.HopStats]) -> some View {
        let slow = TraceHistory.slowHop(stats)
        var prev = 0.0
        let rows = stats.map { s -> Row in
            guard let avg = s.avg else { return Row(s: s, delta: nil, jump: false) }
            defer { prev = avg }
            return Row(s: s, delta: avg - prev, jump: s.n == slow)
        }
        let maxAvg = stats.compactMap(\.avg).max() ?? 1
        let last = stats.last!
        let sel = rows.first { $0.id == step.selectedHop } ?? rows.last!
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 28) {
                stat(String(stats.count), "跳")
                stat(step.reachedTarget ? last.avg.map(Self.ms) ?? "—" : "—", "到目標的平均延遲", unit: "ms")
                stat(step.reachedTarget ? Self.percent(last.loss) : "—", "到目標的掉封包", attention: step.reachedTarget && last.loss > 0)
                stat(slow.map { "#\($0)" } ?? "—", "從這一跳開始變慢", attention: slow != nil)
            }
            if !step.reachedTarget {
                Text("還沒到達目標：最多追 \(step.maxHops) 跳，或目標不回應。")
                    .font(.callout).foregroundStyle(Theme.accent)
            }
            Table(rows, selection: $step.selectedHop) {
                TableColumn("跳") { r in
                    Text(String(r.s.n)).font(Theme.mono(14, .bold))
                        .foregroundStyle(r.jump ? Theme.accent : r.s.silent ? .secondary : .primary)
                }
                .width(min: 28, ideal: 32, max: 40)
                TableColumn("位址 · 名稱") { r in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: r.s.ip ?? "* * *").font(Theme.mono(13, .bold))
                            .foregroundStyle(r.s.silent ? .secondary : .primary)
                        if r.s.silent {
                            Text("不回應，通常不是斷線").font(.caption).foregroundStyle(.secondary)
                        } else if let ip = r.s.ip, let n = step.names[ip], !n.isEmpty {
                            Text(verbatim: n).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .width(min: 110, ideal: 130, max: 150)
                TableColumn("掉封包") { r in
                    Text(r.s.silent ? "—" : Self.percent(r.s.loss)).font(Theme.mono(12))
                        .foregroundStyle(r.s.loss > 0 && !r.s.silent ? Theme.accent : .secondary)
                }
                .width(min: 48, ideal: 56, max: 64)
                TableColumn("平均") { r in Text(r.s.avg.map(Self.ms) ?? "—").font(Theme.mono(13, .bold)) }
                    .width(min: 40, ideal: 48, max: 60)
                TableColumn("最差") { r in Text(r.s.worst.map(Self.ms) ?? "—").font(Theme.mono(12)).foregroundStyle(.secondary) }
                    .width(min: 40, ideal: 48, max: 60)
                TableColumn("比上一跳（ms）") { r in
                    if let avg = r.s.avg, let d = r.delta {
                        // 文字在前：欄位太窄時被切掉的是長條，不是數字
                        HStack(spacing: 6) {
                            Text(verbatim: (d >= 0 ? "+" : "−") + Self.ms(abs(d))).font(Theme.mono(11, r.jump ? .bold : .regular))
                                .foregroundStyle(r.jump ? Theme.accent : .secondary)
                                .frame(width: 40, alignment: .trailing)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(r.jump ? Theme.accent : Color.secondary.opacity(0.45))
                                .frame(width: max(2, avg / maxAvg * 60), height: 8)
                        }
                    }
                }
                .width(min: 110, ideal: 130)
            }
            .alternatingRowBackgrounds(.disabled)
            // ponytail: 依跳數估高度（每列約 31pt），太多跳時表格自己捲動
            .frame(height: min(CGFloat(rows.count) * 31 + 34, 340))
            detail(sel.s)
        }
    }

    private func detail(_ s: TraceHistory.HopStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("第 \(String(s.n)) 跳 · \(s.ip ?? "* * *") · 最近 \(s.samples.count) 輪").font(.callout.weight(.semibold))
                Spacer()
                if let best = s.best, let avg = s.avg, let worst = s.worst {
                    Text(verbatim: "\(Self.ms(best)) / \(Self.ms(avg)) / \(Self.ms(worst)) ms · \(Self.percent(s.loss))")
                        .font(Theme.mono(12)).foregroundStyle(.secondary)
                        .help("最低 / 平均 / 最高 · 掉封包")
                }
            }
            if s.silent {
                Text("這一跳不回應 traceroute，沒有延遲資料。後面的跳有回應的話，通常是設備設定不回應，不是斷線。")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } else {
                let top = (s.worst ?? 1) * 1.1, median = s.median ?? 0
                Chart(Array(s.samples.enumerated()), id: \.offset) { i, v in
                    if let v {
                        BarMark(x: .value("輪", String(i)), y: .value("ms", v), width: .ratio(0.7))
                            .foregroundStyle(v > median * 2 ? Theme.accent : Color.secondary.opacity(0.45))
                    } else {
                        // 沒有回應：底部一小段深橙色
                        BarMark(x: .value("輪", String(i)), yStart: .value("ms", 0), yEnd: .value("ms", top * 0.05), width: .ratio(0.7))
                            .foregroundStyle(Theme.accent.opacity(0.8))
                    }
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: 0...top)
                .chartYAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel().font(Theme.mono(10)) } }
                .frame(height: 100)
                .accessibilityLabel("第 \(String(s.n)) 跳最近幾輪的延遲")
                Text("每一條是一輪。橙色＝比這一跳的中位數慢兩倍以上；底部深橙短條＝那一輪沒有回應。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func stat(_ value: String, _ label: LocalizedStringKey, unit: String? = nil, attention: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(verbatim: value).font(Theme.mono(30, .bold)).foregroundStyle(attention ? Theme.accent : .primary)
                if let unit, value != "—" { Text(verbatim: unit).font(Theme.mono(15, .bold)).foregroundStyle(.secondary) }
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    static func ms(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
    static func percent(_ v: Double) -> String { (v * 100).formatted(.number.precision(.fractionLength(1))) + "%" }
}

// MARK: 設定欄

struct TraceForm: View {
    @Bindable var step: TraceStep
    let busy: Bool

    var body: some View {
        Section {
            Toggle("持續追蹤", isOn: $step.continuous).disabled(busy)
            Picker("間隔", selection: $step.interval) {
                ForEach([1.0, 5, 10], id: \.self) { Text(verbatim: "\(Int($0))s").tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!step.continuous || busy)
            Stepper(value: $step.wait, in: 1...5) {
                LabeledContent("每跳等待") { Text(verbatim: "\(step.wait) s").font(.body.monospaced()) }
            }
            .disabled(busy)
            Stepper(value: $step.maxHops, in: 1...64) {
                LabeledContent("最多跳數") { Text(verbatim: String(step.maxHops)).font(.body.monospaced()) }
            }
            .disabled(busy)
            Toggle("反查名稱", isOn: $step.resolveNames)
        } header: {
            Text("追蹤")
        } footer: {
            Text("用 macOS 內建的 traceroute，不需要管理員權限。每一輪每一跳送 1 個封包，保留最近 \(TraceHistory.keep) 輪。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
        Section("怎麼看") {
            Text("延遲從某一跳開始一路變高，問題通常在那一跳或它前面的線路。中間某跳不回應但後面正常，不用理它。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
        }
    }
}
