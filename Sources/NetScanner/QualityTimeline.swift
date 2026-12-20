import ScannerCore
import SwiftUI

func qualityText(_ state: QualityHistory.State?) -> String {
    switch state {
    case .ok: String(localized: "正常")
    case .warn: String(localized: "不穩")
    case .down: String(localized: "失聯")
    case nil: String(localized: "未監測")
    }
}

func qualityColor(_ state: QualityHistory.State?) -> Color {
    switch state {
    case .ok: .green
    case .down, .warn: Theme.accent
    case nil: .secondary
    }
}

private func duration(_ seconds: Double) -> String {
    let n = max(0, Int(seconds.rounded()))
    return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
}

private func stamp(_ date: Date) -> String {
    date.formatted(date: .numeric, time: .standard)
}

struct QualityMenuLabel: View {
    @Bindable var model: QualityModel
    var body: some View {
        HStack {
            if !model.schedule.active.isEmpty { Image(systemName: "calendar.badge.clock") }
            Image(systemName: model.paused ? "pause.circle" : model.problemCount > 0 ? "exclamationmark.triangle" : "waveform.path.ecg")
            if !model.paused && model.problemCount > 0 { Text(String(model.problemCount)) }
            if model.alertCenter.book.value.outstanding > 0 {
                Image(systemName:"bell.badge")
                Text(String(model.alertCenter.book.value.outstanding))
            }
        }
    }
}

struct QualityMenu: View {
    @Bindable var model: QualityModel
    @Environment(\.openWindow) private var openWindow
    private func show(_ page: Int) {
        model.page = page
        Monitoring.shared.requested = true
        openWindow(id: "main")
        NSApp.activate()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(SiteCatalog.shared.current.name).font(.headline)
                Spacer()
                Text(model.now.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
            }
            HStack {
                ForEach([QualityHistory.State?.some(.ok), .warn, .down, nil], id: \.self) { state in
                    VStack(alignment: .leading) {
                        Text(String(model.targets.filter { model.status($0) == state }.count))
                            .font(Theme.mono(25, .bold)).foregroundStyle(qualityColor(state))
                        Text(qualityText(state)).font(.caption)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let group = model.history.groups(in: DateInterval(start: model.now.addingTimeInterval(-3600), end: model.now)).first {
                HStack {
                    Text(group.id.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                    Text("\(Set(group.members.map(\.ip)).count) 台失聯")
                    Spacer()
                    Text("\(group.members.filter(\.recovered).count) 台已恢復")
                }.font(.callout).padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            Button {
                Monitoring.shared.alertsRequested = true
                openWindow(id:"main")
                NSApp.activate()
            } label: {
                HStack {
                    Label("告警中心",systemImage:"bell.badge")
                    Spacer()
                    Text(verbatim:String(model.alertCenter.book.value.outstanding)).font(Theme.mono(15,.bold))
                }
            }.buttonStyle(.plain)
            if model.denied { Text("通知權限已關閉").foregroundStyle(.secondary) }
            if model.targets.isEmpty { Text("還沒有要監測的主機").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.targets.sorted { (model.status($0) == .down) && (model.status($1) != .down) }, id: \.self) { ip in
                        Button {
                            model.selected = ip
                            show(1)
                        } label: {
                            HStack {
                                Text(verbatim: "." + String(ip & 255)).font(Theme.mono(12)).foregroundStyle(.secondary)
                                Text(verbatim: model.names[ip] ?? IPv4.string(ip)).lineLimit(1)
                                Spacer()
                                if let mode = model.schedule.active[ip] { Text(mode.title).font(.caption).foregroundStyle(Theme.accent) }
                                Text(qualityText(model.status(ip))).foregroundStyle(qualityColor(model.status(ip)))
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(IPv4.string(ip))
                    }
                }
            }.frame(height: CGFloat(min(8, model.targets.count)) * 34)
            Divider()
            HStack {
                Button(model.paused ? LocalizedStringKey("繼續") : "暫停") { model.togglePause() }.disabled(!model.online).disabled(model.targets.isEmpty)
                Button("查看事件") { show(2) }.buttonStyle(AccentButtonStyle())
                Spacer()
                Button("開啟主視窗") { show(1) }
            }
            HStack {
                Button("監測設定…") { model.settings = true; show(1) }
                Spacer()
                Button("結束 NetScanner") { NSApp.terminate(nil) }
            }.buttonStyle(.plain)
        }.padding(16).frame(width: 370)
        .onAppear { model.checkPermission() }
    }
}

struct QualityTabs: View {
    @Bindable var model: QualityModel
    var body: some View {
        HStack {
            Picker("連線品質", selection: $model.page) {
                Text("即時").tag(0)
                Text("歷史").tag(1)
                Text("事件").tag(2)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            if model.denied { Text("通知權限已關閉").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if model.page != 0 {
                Picker("時段", selection: $model.duration) {
                    Text("15 min").tag(900)
                    Text("1 h").tag(3600)
                    Text("6 h").tag(21600)
                    Text("24 h").tag(86400)
                    Text("7 d").tag(604800)
                    if model.days >= 30 { Text("30 d").tag(2592000) }
                    if model.days >= 90 { Text("90 d").tag(7776000) }
                }.frame(width: 120)
            }
            Button("監測設定…") { model.settings = true }
        }
        if !model.error.isEmpty { Text(model.error).foregroundStyle(Theme.accent) }
    }
}

struct QualitySettings: View {
    @Bindable var model: QualityModel
    @AppStorage("qualityMenu") private var menuEnabled = false
    @Environment(\.dismiss) private var dismiss
    @State private var clearing = false
    @State private var retention: Int?
    var body: some View {
        VStack(alignment: .leading) {
            Text("監測設定").font(.title2.bold())
            Form {
                Toggle("顯示在選單列，關窗後繼續監測", isOn: $menuEnabled)
                Section("重要設備通知") {
                    Text("5 秒內多台失聯合併成一則通知。").foregroundStyle(.secondary)
                    if model.denied { Text("通知權限已關閉").foregroundStyle(Theme.accent) }
                    ForEach(model.targets, id: \.self) { ip in
                        Toggle(isOn: Binding(get: { model.alerts.contains(ip) }, set: { enabled in
                            if enabled { model.alerts.insert(ip); model.authorize() } else { model.alerts.remove(ip) }
                        })) {
                            Text(verbatim: [model.names[ip], IPv4.string(ip)].compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                }
                Section(SiteCatalog.shared.current.name) {
                    Picker("保留歷史", selection: Binding(get: { model.days }, set: { days in
                        if days < model.days { retention = days } else { model.days = days }
                    })) {
                        ForEach([7,30,90], id: \.self) { days in Text("\(days) 天").tag(days) }
                    }
                    Button("清除歷史…", role: .destructive) { clearing = true }
                }
            }.formStyle(.grouped)
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(18).frame(width: 475, height: 500)
        .onAppear { model.checkPermission() }
        .alert("清除此案場的監測歷史？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { model.clear() }
        } message: { Text("刪除監測紀錄、事件和歷史註記，保留我的最愛與設備資料。") }
        .alert("縮短期限會刪除過期紀錄", isPresented: Binding(get: { retention != nil }, set: { if !$0 { retention = nil } })) {
            Button("取消", role: .cancel) {}
            Button("套用", role: .destructive) {
                if let retention {
                    model.duration = min(model.duration, retention * 86400)
                    model.days = retention
                }
            }
        }
    }
}

struct QualityTimeline: View {
    @Bindable var model: QualityModel
    let name: (UInt32) -> String
    let search: String
    @State private var note = ""
    @State private var expanded: Set<Date> = []
    private var range: DateInterval {
        DateInterval(start: model.now.addingTimeInterval(-Double(model.duration)), end: model.now)
    }
    private var ips: [UInt32] {
        Set(model.targets).union(model.history.spans.keys).sorted().filter {
            search.isEmpty || (name($0) + " " + IPv4.string($0)).localizedCaseInsensitiveContains(search)
        }
    }
    private func spans(_ ip: UInt32) -> [QualityHistory.Span] {
        (model.history.spans[ip] ?? []).filter { $0.end >= range.start && $0.start <= range.end }
    }
    private func x(_ t: Date, _ w: CGFloat) -> CGFloat {
        min(1, max(0, t.timeIntervalSince(range.start) / range.duration)) * w
    }

    var body: some View {
        let devices = ips
        let selected = devices.first { $0 == model.selected } ?? devices.first { model.status($0) == .down } ?? devices.first
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "ping", title: String(localized: "連線品質")) {
                Text(model.paused ? LocalizedStringKey("已暫停") : "\(model.targets.count) 台 · 每 \(Int(model.interval)) 秒").foregroundStyle(.secondary)
                Button(model.paused ? LocalizedStringKey("繼續") : "暫停") { model.togglePause() }.disabled(!model.online)
                    .buttonStyle(AccentButtonStyle()).disabled(model.targets.isEmpty)
            }
            QualityTabs(model: model)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.page == 1 {
                        if let selected {
                            overview(selected)
                            timeline(devices, selected: selected)
                            details(selected)
                        } else { Text("還沒有要監測的主機").foregroundStyle(.secondary) }
                    }
                    events(devices)
                }
            }
        }.padding(20)
        .onChange(of: selected) { note = "" }
        .onChange(of: model.page, initial: true) {
            if model.page == 2, let first = model.history.groups(in: range).first { expanded.insert(first.id) }
        }
    }

    private func overview(_ ip: UInt32) -> some View {
        let observed = spans(ip).reduce(0) { $0 + $1.duration(in: range) }
        return HStack(alignment: .bottom, spacing: 26) {
            BigStat(value: model.targets.allSatisfy { model.status($0) == nil } ? "—" : String(model.down.count), label: "目前失聯", attention: !model.down.isEmpty)
            metric(duration(observed), "有監測")
            metric(duration(range.duration - observed), "未監測")
            Spacer()
            Text(verbatim: name(ip)).lineLimit(1).foregroundStyle(.secondary)
        }
    }

    private func metric(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: value).font(Theme.mono(22, .bold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func timeline(_ devices: [UInt32], selected: UInt32) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(verbatim: stamp(range.start) + " – " + stamp(range.end)).font(.caption.monospacedDigit())
                Spacer()
                ForEach([QualityHistory.State.ok, .warn, .down], id: \.self) { state in
                    Text(qualityText(state)).foregroundStyle(barColor(state)).font(.caption.bold())
                }
                if !model.schedule.windows.isEmpty { Text("維護時段").font(.caption).foregroundStyle(.blue) }
                Text("╱ 未監測").foregroundStyle(.secondary).font(.caption)
            }
            Divider()
            HStack {
                Text("設備").frame(width: 164, alignment: .leading)
                HStack {
                    ForEach(0..<5) { i in
                        if i > 0 { Spacer(minLength: 0) }
                        let date = range.start.addingTimeInterval(range.duration * Double(i) / 4)
                        Text(date.formatted(date: model.duration >= 86400 ? .numeric : .omitted,
                                            time: model.duration >= 86400 ? .omitted : .shortened))
                    }
                }
                Text("狀態").frame(width: 70, alignment: .trailing)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            ForEach(devices, id: \.self) { ip in
                Button { model.selected = ip } label: {
                    HStack {
                        HStack {
                            Text(verbatim: ".\(ip & 255)").font(Theme.mono(14,.bold))
                            Text(verbatim: name(ip)).lineLimit(1)
                        }.frame(width: 164, alignment: .leading)
                        band(ip)
                        if let mode = model.schedule.active[ip] {
                            Image(systemName: mode == .mute ? "bell.slash" : "pause.circle").help(mode.title)
                        }
                        Text(qualityText(model.status(ip))).foregroundStyle(qualityColor(model.status(ip)))
                            .frame(width: 70, alignment: .trailing)
                    }.padding(8).background(ip == selected ? Color.secondary.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help(IPv4.string(ip))
            }
            HStack {
                Text("預設路由").frame(width: 164, alignment: .leading)
                routeLane
                Button("事件") { model.page = 2 }.frame(width: 70, alignment: .trailing)
            }.padding(.horizontal, 8)
            Divider()
        }
    }

    private func barColor(_ state: QualityHistory.State) -> Color {
        switch state {
        case .ok: Color(white: 0.48)
        case .warn: .yellow
        case .down: Theme.accent
        }
    }

    private func band(_ ip: UInt32) -> some View {
        let list = spans(ip)
        return Canvas { context, size in
            var hatch = Path()
            for i in stride(from: -16, to: Int(size.width), by: 7) {
                hatch.move(to: CGPoint(x: i, y: 16))
                hatch.addLine(to: CGPoint(x: i + 16, y: 0))
            }
            context.stroke(hatch, with: .color(.secondary.opacity(0.55)), lineWidth: 2)
            for span in list {
                let left = x(span.start, size.width)
                let right = x(span.end, size.width)
                guard right > left else { continue }
                context.fill(Path(CGRect(x: left, y: 0, width: max(1,right-left), height: 16)), with: .color(barColor(span.state)))
            }
            for w in model.schedule.windows where w.targets.contains(ip) && w.start < range.end && w.until > range.start {
                let left = x(max(w.start,range.start),size.width)
                let right = x(min(w.until,range.end),size.width)
                if right > left {
                    context.fill(Path(CGRect(x: left, y: 0, width: right-left, height: 3)), with: .color(.blue))
                }
            }
            for route in model.history.routes where range.contains(route.time) {
                let pos = x(route.time, size.width)
                context.fill(Path(CGRect(x: pos, y: 0, width: 1, height: 16)), with: .color(.primary))
            }
        }.frame(height: 16).clipped()
    }

    private var routeLane: some View {
        Canvas { context, size in
            let changes = model.history.routes.filter { $0.time <= range.end }
            for (i, change) in changes.enumerated() {
                let end = i+1 < changes.count ? changes[i+1].time : range.end
                let left = x(change.time, size.width)
                let width = x(end, size.width) - left
                guard width > 0 else { continue }
                context.fill(Path(CGRect(x: left, y: 0, width: 1, height: 22)), with: .color(.primary))
                if width > 40 {
                    let device = change.text.components(separatedBy: " · ")[0]
                    context.draw(Text(verbatim: device).font(.caption.monospaced()), at: CGPoint(x: left + 5, y: 11), anchor: .leading)
                }
            }
        }.frame(height: 22).background(.quaternary)
    }

    private func details(_ ip: UInt32) -> some View {
        let data = spans(ip)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: IPv4.string(ip)).font(Theme.mono(14,.bold))
                Spacer()
                ForEach([QualityHistory.State.ok,.warn,.down], id: \.self) { state in
                    let seconds = data.filter { $0.state == state }.reduce(0) { $0 + $1.duration(in: range) }
                    Text(verbatim: qualityText(state) + " " + duration(seconds)).font(.callout.monospacedDigit())
                }
            }
            if !data.isEmpty {
                DisclosureGroup("取樣區段與平均延遲") {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(data.reversed(), id: \.start) { span in
                            HStack {
                                Text(verbatim: stamp(span.start) + " – " + stamp(span.end))
                                Spacer()
                                Text(qualityText(span.state))
                                Text(verbatim: "\(span.replies)/\(span.count)")
                                Text(verbatim: span.average.map { String(format: "%.1f ms", $0) } ?? "—")
                            }.font(.callout.monospacedDigit())
                        }
                    }
                }
            }
            HStack {
                TextField("加入現場註記…", text: $note)
                Button("儲存註記") {
                    model.history.note(note, at: model.now, ip: ip)
                    model.flush()
                    note = ""
                }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func events(_ devices: [UInt32]) -> some View {
        let groups = model.history.groups(in: range).filter { g in g.members.contains { devices.contains($0.ip) } }
        let log = (model.history.routes + model.history.notes + model.history.breaks)
            .filter { range.contains($0.time) && ($0.ip == nil || devices.contains($0.ip!)) }
            .sorted { $0.time > $1.time }
        return VStack(alignment: .leading, spacing: 10) {
            Text("失聯與恢復").font(.headline)
            if groups.isEmpty { Text("此時段沒有失聯紀錄").foregroundStyle(.secondary) }
            ForEach(groups) { group in
                let latest = Dictionary(grouping: group.members, by: \.ip).compactMap { $0.value.last }
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(group.id) }, set: {
                    if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) }
                })) {
                    ForEach(group.members.sorted { !$0.recovered && $1.recovered }) { event in
                        Button {
                            model.selected = event.ip
                            model.page = 1
                        } label: {
                            HStack {
                                Text(verbatim: name(event.ip)).bold().lineLimit(1).help(IPv4.string(event.ip))
                                Spacer()
                                Text(event.start.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                                if event.recovered {
                                    Text("恢復").foregroundStyle(.green)
                                    Text(event.end.formatted(date: .omitted, time: .standard)).help(stamp(event.end))
                                } else if model.status(event.ip) == .down && model.history.spans[event.ip]?.last?.start == event.start {
                                    Text("仍失聯").foregroundStyle(Theme.accent)
                                } else { Text("未監測").foregroundStyle(.secondary) }
                                Text(verbatim: duration(event.end.timeIntervalSince(event.start))).monospacedDigit()
                            }.padding(.vertical, 8).padding(.horizontal, 10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } label: {
                    HStack {
                        Text(verbatim: stamp(group.id)).monospacedDigit()
                        Text("\(Set(group.members.map(\.ip)).count) 台失聯").foregroundStyle(Theme.accent)
                        Spacer()
                        Text("\(latest.filter(\.recovered).count) 台已恢復")
                    }
                }
            }
            Divider()
            Text("路由與監測紀錄").font(.headline)
            ForEach(log) { item in
                HStack(alignment: .top) {
                    Text(verbatim: stamp(item.time)).monospacedDigit().foregroundStyle(.secondary)
                    if let ip = item.ip { Text(verbatim: name(ip)).bold() }
                    Text(verbatim: item.text).textSelection(.enabled)
                }
            }
        }
    }
}
