import ScannerCore
import SwiftUI

struct ModbusTrendView: View {
    @Bindable var step: ModbusStep
    let trend: ModbusTrend
    let host: ScanHost
    let model: AppModel
    @State private var choosing = false
    @State private var search = ""
    private let colors: [Color] = [.teal, .blue, .purple, .yellow, .pink, .indigo]

    static func label(_ interval: Double) -> String {
        interval < 1 ? "\(Int(interval * 1000)) ms" : "\(number(interval)) s"
    }

    static func number(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        if v == v.rounded(), abs(v) < 1e12 { return Int(v).formatted(.number) }
        return v.formatted(.number.precision(.fractionLength(0...6)))
    }

    private func stamp(_ t: Date) -> String {
        t.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
    }

    private var sameDevice: Bool {
        guard let source = trend.source else { return false }
        return source.siteID == model.site.id && source.ip == host.ip && source.hostKey == model.site.key(host.favoriteKey)
    }

    var body: some View {
        if let last = trend.reads.last {
            if trend.source != nil && !sameDevice {
                ContentUnavailableView("設備身分已變更，請重新輪詢。", systemImage: "arrow.clockwise")
            } else {
                let current = step.cursor ?? last.t
                let position = trend.reads.lastIndex { $0.t <= current } ?? 0
                let read = trend.reads[position]
                let end = step.cursor == nil ? last.t : min(last.t, read.t.addingTimeInterval(150))
                let window = DateInterval(start: end.addingTimeInterval(-300), end: end)
                let visible = trend.reads.filter { window.contains($0.t) }
                let events = trend.events
                let indices = trend.addresses.indices.filter { step.chartAddresses.contains(trend.addresses[$0]) }
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let now = step.cursor == nil ? context.date : read.t
                    VStack(alignment: .leading, spacing: 8) {
                        tools(now)
                        timelineHeader(read, window, now)
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(indices, id: \.self) { index in
                                    lane(index, position, now, window, visible)
                                    Divider()
                                }
                                contextRows(window)
                                Text("橘色為讀取失敗，點選圖表可同步回看。")
                                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
                            }
                        }
                        .frame(minHeight: 80)
                        eventPanel(events)
                    }
                }
                .onAppear { if step.chartAddresses.isEmpty { step.resetCharts() } }
                .onChange(of: trend.reads.first?.t) {
                    if let cursor = step.cursor, let first = trend.reads.first?.t, cursor < first { step.cursor = first }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tools(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let source = trend.source {
                HStack {
                    Text(verbatim: "Unit \(source.unit) · \(source.table.title) · \(Self.label(source.interval))")
                    Spacer()
                    Text("過期門檻")
                    Text(verbatim: Self.label(source.interval * Double(step.freshnessCycles)))
                }.font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button("顯示點位…") { choosing = true }
                    .popover(isPresented: $choosing) { pointPicker }
                if step.isPolling {
                    Button(step.paused ? LocalizedStringKey("繼續") : "暫停") { step.togglePause() }
                }
                if step.cursor != nil {
                    Button("回到最新") { step.cursor = nil }
                }
                Spacer(minLength: 0)
                Button("匯出 CSV") { step.exportTrendCSV() }.disabled(step.chartAddresses.isEmpty)
                SaveEvidenceButton(archive: model.evidence) {
                    guard step.cursor == nil, sameDevice, !step.paused, let active = step.trend,
                          let item = active.evidence(matching: step.source(ip: host.ip), at: Date(), cycles: step.freshnessCycles,
                                                     selected: step.chartAddresses, labels: step.labels) else {
                        throw ModbusError.invalid(String(localized: "讀值已失效，請重新讀取。"))
                    }
                    return item
                }
                .disabled(step.cursor != nil || step.paused || trend.source != step.source(ip: host.ip) ||
                          !trend.isFresh(at: now, cycles: step.freshnessCycles))
            }.controlSize(.small)
        }
    }

    private var pointPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("顯示點位").font(.headline)
            TextField("搜尋名稱或位址", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(trend.addresses.filter { address in
                        search.isEmpty || String(address).contains(search) ||
                            (step.labels[address]?.name ?? "").localizedCaseInsensitiveContains(search)
                    }, id: \.self) { address in
                        let chosen = step.chartAddresses.contains(address)
                        Toggle(isOn: Binding(get: { chosen }, set: { enabled in
                            if enabled { step.chartAddresses.insert(address) }
                            else { step.chartAddresses.remove(address) }
                        })) {
                            Text(verbatim: "\(address)　" + (step.labels[address]?.name ?? ""))
                        }
                        .disabled(chosen ? step.chartAddresses.count == 1 : step.chartAddresses.count >= 6)
                    }
                }
            }.frame(height: 215)
            HStack {
                Text(verbatim: "\(step.chartAddresses.count) / 6")
                Spacer()
                Button("完成") { choosing = false }
            }
        }.padding().frame(width: 290)
    }

    private func timelineHeader(_ read: ModbusTrend.Read, _ window: DateInterval, _ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(step.cursor == nil ? LocalizedStringKey("最新") : "歷史讀值")
                Text(stamp(read.t)).monospacedDigit()
                if read.regs != nil && step.cursor == nil && !trend.isFresh(at: now, cycles: step.freshnessCycles) {
                    Text("已過期").foregroundStyle(Theme.accent)
                } else {
                    Text(read.status.title).foregroundStyle(read.status.failed ? Theme.accent : Color.secondary)
                }
                Spacer()
                Text("最後有效值")
            }
            HStack {
                Text(window.start, format: .dateTime.hour().minute().second())
                Spacer()
                Text(window.end, format: .dateTime.hour().minute().second())
            }.monospacedDigit().padding(.leading, 124).padding(.trailing, 120)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func lane(_ index: Int, _ position: Int, _ now: Date, _ window: DateInterval, _ reads: [ModbusTrend.Read]) -> some View {
        let address = trend.addresses[index]
        let label = step.labels[address]
        let color = colors[index % colors.count]
        let point = trend.point(index, at: position, now: now, cycles: step.freshnessCycles, label: label)
        let values = reads.map { $0.value(index, label: label) }
        let stats = ModbusTrend.stats(values.compactMap { $0 })
        func value(_ v: Double?) -> String {
            guard let v else { return "—" }
            let text = ModbusTrend.display(v, label: label)
            return label?.withUnit(text) ?? text
        }
        return HStack(spacing: 8) {
            Button {
                step.trendSelected = index
                step.labelAddress = address
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(address)  " + (label?.name ?? "")).foregroundStyle(color).bold()
                    Text(value(point.current)).font(Theme.mono(16, .bold))
                    if let label {
                        let offset = label.offset == 0 ? "" : (label.offset > 0 ? " + " : " − ") + Self.number(abs(label.offset))
                        Text(verbatim: "× " + Self.number(label.scale) + offset).font(.caption2).foregroundStyle(.secondary)
                    }
                }.lineLimit(1).minimumScaleFactor(0.72).frame(width: 116, alignment: .leading)
            }.buttonStyle(.plain).help("標籤")
            TrendPlot(reads: reads, values: values, color: color, window: window, cursor: step.cursor, stats: stats)
                .frame(height: 58)
                .contentShape(Rectangle())
                .overlay {
                    GeometryReader { proxy in
                        Color.clear.contentShape(Rectangle()).onTapGesture { location in
                            let t = window.start.addingTimeInterval(window.duration * location.x / max(1, proxy.size.width))
                            step.cursor = reads.min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) }?.t
                        }
                    }
                }
                .help([String(localized: "最小") + " " + value(stats?.min), String(localized: "平均") + " " + value(stats?.avg),
                       String(localized: "最大") + " " + value(stats?.max)].joined(separator: " · "))
            VStack(alignment: .trailing, spacing: 3) {
                Text(value(point.last)).font(Theme.mono(13, .bold))
                if let time = point.time { Text(stamp(time)).monospacedDigit().font(.caption).foregroundStyle(.secondary) }
                if point.expired { Text("已過期").font(.caption.bold()).foregroundStyle(Theme.accent) }
            }.lineLimit(1).minimumScaleFactor(0.75).frame(width: 112, alignment: .trailing)
        }.padding(.vertical, 7)
    }

    @ViewBuilder private func contextRows(_ window: DateInterval) -> some View {
        let quality = Monitoring.shared.quality
        if quality.site.id == model.site.id {
            let result = quality.history.result(for: host.ipValue, in: window)
            let routes = quality.history.routes.filter { window.contains($0.time) }
            let prior = quality.history.routes.last { $0.time < window.start }
            HStack {
                Text("連線品質").frame(width: 116, alignment: .leading)
                Canvas { ctx, size in
                    for s in result.segments {
                        let x = size.width * s.start.timeIntervalSince(window.start) / window.duration
                        let w = size.width * s.end.timeIntervalSince(s.start) / window.duration
                        ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(s.band.tint))
                    }
                }.frame(height: 9).clipShape(Capsule())
                Text(result.loss == nil ? String(localized: "未取樣") : result.values[2] + " " + String(localized: "掉封包"))
                    .frame(width: 112, alignment: .trailing)
            }.padding(.top, 10)
            HStack {
                Text("本機路由").frame(width: 116, alignment: .leading)
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(x: 0, y: 5, width: size.width, height: 1)), with: .color(.secondary))
                    for route in routes {
                        let x = size.width * route.time.timeIntervalSince(window.start) / window.duration
                        ctx.fill(Path(CGRect(x: x-1, y: 0, width: 2, height: 11)), with: .color(.primary))
                    }
                }.frame(height: 12)
                Text(routes.last.map { stamp($0.time) } ?? "—").frame(width: 112, alignment: .trailing)
            }.padding(.vertical, 7)
            if let prior {
                Text(verbatim: stamp(prior.time) + "  ·  " + prior.text).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(routes) { route in
                Text(verbatim: stamp(route.time) + "  ·  " + route.text).foregroundStyle(.secondary)
            }
        }
    }

    private func eventPanel(_ events: [PollEvent]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { step.showingEvents.toggle() } label: {
                    Label(String(localized: "通訊事件") + "  \(events.count)", systemImage: step.showingEvents ? "chevron.down" : "chevron.right")
                }.buttonStyle(.plain).bold()
                Spacer()
                if let last = events.last {
                    Text(last.status.title).foregroundStyle(last.status.failed ? Theme.accent : Color.green)
                    if last.status.failed { Text(verbatim: "×\(last.count)") }
                    Text(stamp(last.start)).font(.caption).monospacedDigit()
                }
            }
            if step.showingEvents {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(events.reversed()) { e in
                            Button {
                                step.cursor = e.start
                            } label: {
                                HStack {
                                    Text(e.status.title).foregroundStyle(e.status.failed ? Theme.accent : Color.green)
                                    Text(verbatim: "×\(e.count)")
                                    Spacer()
                                    Text(verbatim: stamp(e.start) + (e.status.failed ? " – " + stamp(e.end) : ""))
                                    if e.status.failed { Text(Self.label(e.end.timeIntervalSince(e.start))) }
                                }.font(.caption).monospacedDigit().contentShape(Rectangle())
                            }.buttonStyle(.plain).padding(.vertical, 3)
                                .background(step.cursor == e.start ? Theme.accent.opacity(0.15) : Color.clear)
                        }
                    }
                }.frame(height: min(98, CGFloat(events.count)*26))
            }
        }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct TrendPlot: View {
    let reads: [ModbusTrend.Read]
    let values: [Double?]
    let color: Color
    let window: DateInterval
    let cursor: Date?
    let stats: ModbusTrend.Stats?

    var body: some View {
        Canvas { ctx, size in
            func x(_ t: Date) -> CGFloat { size.width * t.timeIntervalSince(window.start) / window.duration }
            let low = stats?.min ?? 0, high = stats?.max ?? 1
            for tick in 0...5 {
                ctx.fill(Path(CGRect(x: size.width * Double(tick)/5, y: 0, width: 1, height: size.height)), with: .color(.secondary.opacity(0.22)))
            }
            var path = Path()
            var previous = false
            for (i, read) in reads.enumerated() {
                let left = x(read.t)
                guard let v = values[i] else {
                    previous = false
                    if read.status.failed {
                        let right = i+1 < reads.count ? x(reads[i+1].t) : left + 1
                        ctx.fill(Path(CGRect(x: min(size.width-2,left), y: 0, width: max(2,right-left), height: size.height)), with: .color(Theme.accent.opacity(0.32)))
                    }
                    continue
                }
                let y = high == low ? 0.5 : (high-v)/(high-low)
                let p = CGPoint(x: left, y: 5 + y * (size.height-10))
                if previous { path.addLine(to: p) } else { path.move(to: p) }
                if !previous || i == reads.count-1 {
                    ctx.fill(Path(ellipseIn: CGRect(x: left-2, y: p.y-2, width: 4, height: 4)), with: .color(color))
                }
                previous = true
            }
            ctx.stroke(path, with: .color(color), lineWidth: 1.8)
            if let cursor {
                ctx.fill(Path(CGRect(x: x(cursor), y: 0, width: 1, height: size.height)), with: .color(.primary))
            }
        }
    }
}
