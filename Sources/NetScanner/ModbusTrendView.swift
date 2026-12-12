import Charts
import ScannerCore
import SwiftUI

/// Modbus 輪詢趨勢：上方是選取位址的大圖，下面每個位址一列（各自縮放的小圖）
struct ModbusTrendView: View {
    @Bindable var step: ModbusStep
    let trend: ModbusTrend
    static let span: TimeInterval = 300

    static func label(_ interval: Double) -> String {
        interval < 1 ? "\(Int(interval * 1000)) ms" : "\(Int(interval)) s"
    }

    static func number(_ v: Double?) -> String {
        guard let v else { return "—" }
        if v == v.rounded(), abs(v) < 1e12 { return Int(v).formatted(.number) }
        return v.formatted(.number.precision(.fractionLength(0...2)))
    }

    private struct Point: Identifiable { let id: Int; let t: Date; let v: Double; let seg: Int }

    /// 讀取失敗的地方斷開線
    private func points(_ s: [(t: Date, v: Double?)]) -> [Point] {
        var seg = 0, out: [Point] = []
        for (i, p) in s.enumerated() {
            guard let v = p.v else { seg += 1; continue }
            out.append(Point(id: i, t: p.t, v: v, seg: seg))
        }
        return out
    }

    private struct Row: Identifiable {
        let id: Int
        let address: Int
        let stats: ModbusTrend.Stats?
        let series: [(t: Date, v: Double?)]
    }

    var body: some View {
        let now = trend.reads.last?.t ?? Date()
        let since = now.addingTimeInterval(-Self.span)
        let rows = trend.addresses.enumerated().map { i, a in Row(id: i, address: a, stats: trend.stats(i, since: since), series: trend.series(i, since: since)) }
        let sel = rows.indices.contains(step.trendSelected ?? -1) ? rows[step.trendSelected!] : rows.first
        VStack(alignment: .leading, spacing: 8) {
            if let sel { detail(sel, now: now, failures: trend.reads.filter { $0.t >= since && $0.regs == nil }.map(\.t)) }
            Table(rows, selection: $step.trendSelected) {
                TableColumn("位址") { r in Text(String(r.address)).font(Theme.mono(14, .bold)) }
                    .width(min: 52, ideal: 60)
                TableColumn("最新") { r in Text(Self.number(r.stats?.last)).font(Theme.mono(14, .bold)) }
                    .width(min: 56, ideal: 64)
                TableColumn("趨勢 · 5 分鐘") { r in sparkline(r, selected: r.id == sel?.id, now: now) }
                    .width(min: 80, ideal: 96)
                TableColumn("最小") { r in Text(Self.number(r.stats?.min)).font(Theme.mono(12)).foregroundStyle(.secondary) }
                    .width(min: 48, ideal: 52)
                TableColumn("最大") { r in Text(Self.number(r.stats?.max)).font(Theme.mono(12)).foregroundStyle(.secondary) }
                    .width(min: 48, ideal: 52)
                TableColumn("變化") { r in
                    let d = r.stats.map { $0.last - $0.first } ?? 0
                    Text(d == 0 ? "0" : (d > 0 ? "+" : "−") + Self.number(abs(d))).font(Theme.mono(12))
                        .foregroundStyle(d == 0 ? .secondary : .primary)
                }
                .width(min: 56, ideal: 60)
            }
            .alternatingRowBackgrounds(.disabled)
            // ponytail: 欄寬照「1100 寬視窗＋開著設定欄」排；更窄時最右兩欄要捲動才看得到
            Text(step.isPolling ? LocalizedStringKey("輪詢中不能寫入，按「停止輪詢」後再寫。") : "按「讀取」回到一般讀取；關掉右側「輪詢」開關，執行鈕就只讀一次。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func detail(_ r: Row, now: Date, failures: [Date]) -> some View {
        let lo = r.stats?.min ?? 0, hi = r.stats?.max ?? 1
        let pad = max((hi - lo) * 0.1, hi == lo ? 1 : 0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text("位址").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: "\(r.address) = \(Self.number(r.stats?.last))").font(Theme.mono(26, .bold))
                Spacer(minLength: 12)
                ForEach([("最小", r.stats?.min), ("平均", r.stats.map { ($0.avg * 10).rounded() / 10 }), ("最大", r.stats?.max)], id: \.0) { label, v in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: Self.number(v)).font(Theme.mono(16, .bold))
                        Text(LocalizedStringKey(label)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Button("匯出 CSV") { step.exportTrendCSV() }.controlSize(.small)
            }
            Chart {
                ForEach(failures, id: \.self) { t in
                    RuleMark(x: .value("時間", t)).foregroundStyle(Theme.accent.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 2))
                }
                ForEach(points(r.series)) { p in
                    LineMark(x: .value("時間", p.t), y: .value("值", p.v), series: .value("段", p.seg))
                        .foregroundStyle(Theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 1.75, lineJoin: .round))
                }
            }
            .chartXScale(domain: now.addingTimeInterval(-Self.span)...now)
            .chartYScale(domain: (lo - pad)...(hi + pad))
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute()).font(Theme.mono(10))
                }
            }
            .chartYAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel().font(Theme.mono(10)) } }
            .frame(height: 170)
            .accessibilityLabel("位址 \(r.address) 最近 5 分鐘的值")
            Text("淡橙色直條＝那次讀取失敗（逾時或例外）。點下面表格的一列可以換一個位址。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func sparkline(_ r: Row, selected: Bool, now: Date) -> some View {
        let lo = r.stats?.min ?? 0, hi = r.stats?.max ?? 1
        let pad = hi == lo ? 1 : 0.0
        return Chart(points(r.series)) { p in
            LineMark(x: .value("時間", p.t), y: .value("值", p.v), series: .value("段", p.seg))
                .foregroundStyle(selected ? Theme.accent : .secondary)
                .lineStyle(StrokeStyle(lineWidth: 1.25))
        }
        .chartXScale(domain: now.addingTimeInterval(-Self.span)...now)
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}
